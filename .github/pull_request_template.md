## What this changes

<!-- One or two sentences. Link the issue if there is one. -->

## How I checked it

- [ ] `make test`
- [ ] `make app && make selftest && make prompt-check`
- [ ] UI change: before and after screenshots attached (`make screenshots`)
- [ ] End-to-end probes run (which ones?):

## Safety

- [ ] New actions that send, delete, pay or write outside safe places are classified in `Agent/Policy.swift`, with a test
- [ ] No keys, tokens, personal data or personal screenshots in the diff
