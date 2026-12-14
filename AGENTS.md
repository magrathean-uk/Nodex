# Nodex

Nodex is an iOS monitoring client. Keep it agentless. No server installation or remote configuration change belongs in a client verification task.

Start with a synthetic host and an expected display state. Distinguish a fresh measurement, an unavailable sample and a stale cached result. Keep personal hostnames, terminal output and connection material out of tests, screenshots and reports.

For policy changes use `swift test --package-path Packages/NodexCore`. For application logic use `swift test --package-path QA/LogicChecks`. The migration test reads models from the original `v6.1.0` tag. Check that the tag and its history are present before running the logic suite. Inspect `QA/fast-checks.sh` before a broader local run. The UI test scheme is `Nodex Dev`. Use the current build configuration described in `.github/CONTRIBUTING.md`.

Keep vendored packages and licences intact. Store build archives, screenshots, simulator results and VM disks outside the repository. Separate package, simulator and device evidence. Store submission is a distinct release decision.
