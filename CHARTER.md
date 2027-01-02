# Factory for Mac and iPhone

Purpose: the two native apps of the factory and the Swift code they share.

## Boundary

- The apps know the engine only through its published HTTP contract. They import none of its code and need no checkout of it to build or test. `contract/` and the generated files are copies that the engine writes.
- The engine knows nothing of the apps and doesn't wait for them. What it promises is that an answer once published keeps its fields.
- `Mac/` and `Phone/` hold only screens and depend on `FactoryKit`, never on each other. Everything both need is in `FactoryKit`.
- In `FactoryKit`, `Package.swift` says which target may use which. Only `FactoryAPI` talks to a network, a Keychain or a file of the owner. No app links `FactoryCheck`, and a release holds nothing of `FactoryStandIn`.
- No package of anybody else. The one file of somebody else is the font Inter in `Phone/`, with its licence.

Paths in the charters that start with `apps/` or `packages/` name files of the engine's repository.
