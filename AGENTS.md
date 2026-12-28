# Agent instructions

Read `README.md` first: it says how the code is laid out, how a screen is built and how to test. Then read the `CHARTER.md` of what you change. A change to a charter is a change of a boundary. Its reviewer checks that the charter describes the change truly and that it loosens no boundary. Ask the owner only about a fork: a choice that came up in the work, that neither the architecture nor common sense decides, and whose options pull later work in directions that don't fit together.

- This repository is public. Name no private document, ticket, path, login or signing team in code, commits or branch names.
- Never edit what comes from the engine (`contract/`, `generated/`, `board-cases.json`). README says how to take over a newer version.
- Add no package of anybody else, and no web view.
- A new main screen joins the screen checks of its app.
- Run no test that needs a signing team or a real login. Delete each simulator that you made.
