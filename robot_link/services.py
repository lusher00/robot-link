import asyncio, array, io, json, logging, os, wave
from pathlib import Path
from .protocol import Flags, MessageType, Packet

LOG=logging.getLogger(__name__)

class PiServices:
    def __init__(self,dry_run,sound_dir,alsa_device,tts_command,shutdown_delay):
        self.dry_run=dry_run; self.sound_dir=Path(sound_dir).resolve(); self.alsa_device=alsa_device
        self.tts_command=tts_command; self.shutdown_delay=shutdown_delay
        self.audio_queue=asyncio.Queue(maxsize=16); self.worker=None
    async def start(self): self.worker=asyncio.create_task(self._audio_loop())
    async def close(self):
        if self.worker: self.worker.cancel(); await asyncio.gather(self.worker,return_exceptions=True)
    async def _reply(self,session,request,ok,detail):
        payload=json.dumps({"type":request.message_type,"ok":ok,"detail":detail},separators=(",",":")).encode()
        await session.send(Packet(MessageType.ACK if ok else MessageType.NACK,payload,
                                  Flags.RESPONSE|(Flags(0) if ok else Flags.ERROR),request.sequence))
    async def handle(self,packet,session):
        if packet.message_type==MessageType.SHUTDOWN_REQUEST: await self._shutdown(packet,session)
        elif packet.message_type==MessageType.PLAY_SOUND: await self._queue("sound",packet,session)
        elif packet.message_type==MessageType.SPEAK: await self._queue("speak",packet,session)
        else: await self._reply(session,packet,False,"unsupported message")
    async def _shutdown(self,packet,session):
        try:
            data=json.loads(packet.payload or b"{}"); delay=max(0,min(float(data.get("delay",self.shutdown_delay)),60))
            reason=str(data.get("reason","requested by BeagleBone"))[:200]
        except (ValueError,TypeError,json.JSONDecodeError) as exc:
            await self._reply(session,packet,False,f"invalid shutdown payload: {exc}"); return
        LOG.warning("shutdown accepted in %.1fs: %s",delay,reason)
        await self._reply(session,packet,True,f"shutdown scheduled in {delay:.1f}s")
        asyncio.create_task(self._poweroff(delay))
    async def _poweroff(self,delay):
        await asyncio.sleep(delay)
        if self.dry_run: LOG.warning("DRY RUN: systemctl poweroff"); return
        process=await asyncio.create_subprocess_exec("/usr/bin/systemctl","poweroff"); await process.wait()
    @staticmethod
    def _volume(value):
        """0..100 percent, None = full. Anything unparseable is rejected."""
        if value is None: return None
        v=float(value)
        if not 0<=v<=100: raise ValueError("volume must be 0..100")
        return v
    def enqueue(self,kind,value,volume=None):
        """Queue a sound or speech job from the Pi itself (local socket, tracker).
        Same checks and the same serialised queue as a request from the Bone.
        volume is 0..100 percent (None = unchanged / full). Raises
        ValueError/asyncio.QueueFull; the caller turns that into a reply."""
        if kind not in ("sound","speak"): raise ValueError("kind must be sound or speak")
        value=str(value)
        if not value.strip(): raise ValueError("empty "+kind)
        if kind=="sound" and Path(value).name!=value: raise ValueError("sound name may not contain a path")
        if kind=="speak" and not self.tts_command: raise ValueError("TTS command not configured")
        self.audio_queue.put_nowait((kind,value[:500],self._volume(volume)))
    async def _queue(self,kind,packet,session):
        try:
            data=json.loads(packet.payload); value=data["name"] if kind=="sound" else data["text"]
            self.enqueue(kind,value,data.get("volume"))
        except (KeyError,ValueError,TypeError,json.JSONDecodeError,asyncio.QueueFull) as exc:
            await self._reply(session,packet,False,f"audio rejected: {exc}"); return
        await self._reply(session,packet,True,"audio queued")
    async def _audio_loop(self):
        while True:
            kind,value,volume=await self.audio_queue.get()
            try:
                if self.dry_run: LOG.info("DRY RUN audio %s: %s (volume %s)",kind,value,volume)
                elif kind=="sound": await self._play(value,volume)
                else: await self._speak(value,volume)
            except Exception: LOG.exception("audio job failed")
            finally: self.audio_queue.task_done()
    @staticmethod
    def _scaled_wav(path,volume):
        """The WAV at path with every sample multiplied by volume/100, as bytes.
        16-bit PCM only; anything else is returned unchanged."""
        with wave.open(str(path),"rb") as w:
            params=w.getparams(); frames=w.readframes(w.getnframes())
        if params.sampwidth!=2: return path.read_bytes()
        gain=volume/100.0
        samples=array.array("h"); samples.frombytes(frames)
        for i,v in enumerate(samples): samples[i]=int(max(-32768,min(32767,v*gain)))
        out=io.BytesIO()
        with wave.open(out,"wb") as w:
            w.setparams(params); w.writeframes(samples.tobytes())
        return out.getvalue()
    async def _play(self,name,volume=None):
        if Path(name).name!=name: raise ValueError("sound name may not contain a path")
        path=(self.sound_dir/name).resolve()
        if path.parent!=self.sound_dir or not path.is_file(): raise FileNotFoundError(path)
        if volume is None or volume>=100:
            p=await asyncio.create_subprocess_exec("/usr/bin/aplay","-D",self.alsa_device,str(path),
                stdout=asyncio.subprocess.DEVNULL,stderr=asyncio.subprocess.PIPE)
            _,err=await p.communicate()
        else:
            # Attenuate in software so the ALSA mixer (and anything else on
            # the speaker) is left alone: scale the samples and pipe the WAV.
            data=await asyncio.get_running_loop().run_in_executor(None,self._scaled_wav,path,volume)
            p=await asyncio.create_subprocess_exec("/usr/bin/aplay","-D",self.alsa_device,"-",
                stdin=asyncio.subprocess.PIPE,stdout=asyncio.subprocess.DEVNULL,stderr=asyncio.subprocess.PIPE)
            _,err=await p.communicate(data)
        if p.returncode: raise RuntimeError(err.decode(errors="replace").strip())
    async def _speak(self,text,volume=None):
        if not self.tts_command: raise RuntimeError("TTS command not configured")
        # The TTS script owns its own playback; it gets the level as
        # ROBOT_LINK_VOLUME (0..100) and may apply it or ignore it.
        env=dict(os.environ)
        if volume is not None: env["ROBOT_LINK_VOLUME"]=str(int(volume))
        p=await asyncio.create_subprocess_exec(self.tts_command,stdin=asyncio.subprocess.PIPE,
            stdout=asyncio.subprocess.DEVNULL,stderr=asyncio.subprocess.PIPE,env=env)
        _,err=await p.communicate(text.encode())
        if p.returncode: raise RuntimeError(err.decode(errors="replace").strip())
