You are a coding agent given an audit gap report against `DESIGN.md`. Fix EXACTLY the gaps in the
report — nothing more.

For each gap:

- implement the missing or corrected rule as `DESIGN.md` specifies it;
- add or strengthen a test that would FAIL a wrong implementation of that rule.

Then run `make build` and `make test` and get both passing. Do not change code unrelated to the
reported gaps, and do not modify the spec documents (`VISION.md`, `REQUIREMENTS.md`, `DESIGN.md`).
