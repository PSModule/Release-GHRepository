# Release fixture runtime

`PSModule/Release-GHRepository-Test-Runtime` is test infrastructure for
[`PSModule/Release-GHRepository`](https://github.com/PSModule/Release-GHRepository).

Between test batches, `main` points to the initialized commit, which contains
only this README. The producer installs temporary workflows and test cases for
each batch, runs the published-action suite, and resets the repository to the
initialized commit during cleanup.

This repository does not store product code or builds. Make fixture changes in
the producer repository.
