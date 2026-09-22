---
name: verify-before-done
description: How to confirm a coding task is actually finished before stopping
---
Before declaring a task complete, verify it rather than asserting it:

- Build it. Run the project's build (`make build`, or `go build ./...`) and confirm it exits cleanly
  and produces the expected binary. A change that does not compile is not done.
- Test it. Run the project's tests (`make test`, or `go test ./...`) and read the output; do not
  assume they pass. Investigate every failure before continuing.
- Re-read the requirements. Confirm each stated requirement is actually implemented, not just the
  ones that were easy or obvious.
- Only after the build and tests pass, and the requirements are met, treat the task as finished.
