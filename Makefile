# Papers-Please -- build-staleness guard (stamp on success, check at the gate).

.PHONY: test check demo

test:
	./tests/test-papers-please.sh

check:
	@for f in lib/papers-please.sh tools/papers-please.sh examples/demo.sh tests/test-papers-please.sh; do bash -n "$$f" || exit 1; done
	./tests/test-papers-please.sh

demo:
	./examples/demo.sh
