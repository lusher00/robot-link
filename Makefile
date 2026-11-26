.PHONY: test deploy deploy-bone deploy-pi sync status test-boards

# Local
test:
	python3 -m unittest discover -s tests -v

# From the Mac to the boards (see tools/deploy.sh; git stays on the Mac)
deploy:
	tools/deploy.sh both install
deploy-bone:
	tools/deploy.sh bone install
deploy-pi:
	tools/deploy.sh pi install
sync:
	tools/deploy.sh both sync
status:
	tools/deploy.sh both status
test-boards:
	tools/deploy.sh both test
