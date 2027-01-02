<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/mark-dark.svg">
  <img src="assets/mark-light.svg" width="64" alt="Factory mark: three blocks that form an F">
</picture>

# Factory for Mac and iPhone

The apps with which an owner looks after a [factory](https://github.com/acharapakha/factory): what needs a decision, the board, each item and each change. The factory itself, called the engine here, lives in its own repository and works without them.

Native apps in Swift 6 and SwiftUI, for macOS 26 and iOS 26 and later. They use no web view and no package of anybody else.

- `Mac/`, `Phone/`: the screens of each app. Xcode finds new files there by itself, so the project file rarely changes.
- `FactoryKit/Sources/FactoryModel`: what the screens show, the states of a screen and of a command, the controllers, `FactoryDesk`, which holds them and is the only one that sends, and `FactorySource`, the only way to the factory.
- `FactoryKit/Sources/FactoryStandIn`: a made-up factory with a scenario for each state that is hard to reach. A release build has nothing of it.
- `FactoryKit/Sources/FactoryAPI`: the real factory over HTTP. Each command is noted on the device before it is sent, once, and the note goes when the owner has seen its end. The iPhone keeps no data of the factory: its notes are only in memory, it saves no project, and in the background it drops what it has shown and its notes. A note holds the ID, the operation, the subject and digests. A direct refusal adds only a known problem code or an unknown marker. No authenticator code or private reason is saved. `FactorySession` leads from the start of an app to a source: sign-in, project, and a command from before. An app has one, shared by all its windows. The login is behind `LoginStore`.
- `FactoryKit/Sources/FactoryEntry`: `FactoryGate`, the page that stands before the screens while there is no desk, and `SignOutButton`. On the iPhone it also covers everything while the app is not active. That was checked by hand: with a sheet open, the picture that the system keeps of the app showed only the cover.
- `FactoryKit/Sources/FactoryDiff`: a stored change to read before a decision, with `DiffView(change:)`. Its `CHARTER.md` says what it promises.
- `generated/` and `contract/`: what comes from the engine, see below.

Both apps link the one product `FactoryKit`. A new target is added to its list in `Package.swift`.

## What comes from the engine

These files are the engine's and are never edited here. `contract/engine-commit` names the commit of the engine they come from.

| File | What it is |
|---|---|
| `FactoryKit/Sources/FactoryModel/generated/Words.swift` | the words of the terminal and of the board |
| `FactoryKit/Sources/FactoryAPI/generated/Wire.swift` | the types of the published HTTP contract, for the calls the apps make |
| `FactoryKit/Tests/FactoryModelTests/generated/cases.json` | facts and the sentence that the terminal says about them |
| `FactoryKit/Tests/FactoryBoardTests/Fixtures/board-cases.json` | tickets and what the board has to show of them |
| `contract/examples/` | example answers of the contract, which the tests read |

Until the engine releases them as a package, they are taken over by hand. In a checkout of the engine with its packages installed:

```bash
node scripts/apple-generate.ts <folder of this repository>
```

It writes all of them and the commit. Run the tests, and open a pull request with the result. A call that the apps don't make yet is first added to the lists at the top of the engine's `scripts/apple-wire.ts`.

`tokens.json` holds the colours and sizes, and belongs to the apps. After a change, `python3 scripts/generate-tokens.py` writes `GeneratedTokens.swift`. The iPhone has the colours of the web board, light or dark as the phone is set, and its font, Inter, in `Phone/Inter.ttf`. The board has a file of its own with the same values: change both. The Mac app keeps its two themes.

## Build a screen

1. Take the `FactoryDesk` that `FactoryGate` gives, or make one with the made-up source. There is one for the whole app and it lives as long as the sign-in: what was sent and how it ended stays there when a page goes. The app starts `desk.run()` once with `.task`. It keeps `desk.board` up to date and asks about all that is outstanding; `desk.queue.run()` runs only while tickets are shown.
2. A page calls `desk.open(subject)` before it is shown and `desk.close(subject)` when it is gone for good. Between them `desk.approval(id)` and `desk.command(subject)` are there. It reads them from the desk each time, for a request that changed is opened anew. The page starts their `run()`, or `ScreenController.detail(of: id, source)`, with `.task`. That stops when the view is gone.
3. Show each case of `state`. An old answer stays visible with `staleNote`, and `item.status(in: state)` then promises and offers nothing. Everything is sorted and worded already, so a view does no work. How a request was closed is `approval.end` and not the card's, for a card can be older than what was done here.
4. Send with a confirmation. `desk.offers(subject)` says for which commands there can be one. `desk.confirm(.command(kind), about: subject)` makes `desk.confirmation`: show its `facts`, for an approval with all lines. A start shows `text` and `changes` with `TicketTextView` as soon as the text is there. An approval and a start are `.asking` at first, and unread: put `.factoryRead(reading)` on all that stands beside the last yes, and call `desk.hasShownAll(confirmation.id)` when `reading.isWhole`. Until then show `Confirmation.unreadText` and a "Read on" button that calls `reading.readOn(scroll)`, the way for a keyboard and VoiceOver. The button is there when `isComplete(words)` says so, and calls `desk.carryOut(confirmation.id, words)`. Don't close the confirmation before that, for it is what is compared and sent. Call `desk.checkConfirmation()` when `desk.isConfirmationValid` changes. `desk.goBack()`, `close` and another confirmation make it void, with any late answer to it. `desk.note` says why one closed by itself. While its facts are old it stays open and nothing can be sent: `desk.checkingProblem` says why there is nothing newer.
5. A command is sent once. While its end is unknown it is asked for, and the owner can stop that with a confirmation of `.giveUp` where `state.canGiveUp` says so. The next command is offered when the owner has read the end, `dismiss()`. That end stays, with `isStuck`, until its note is gone from the device. `desk.outstanding` is what the owner still has to read, and each approval that can perhaps be taken back: show a way to all of it on every page. `desk.startHold(of: key)` says why a ticket can't be started.
6. Look at it in every scenario.

## What a command is bound to

- An approval, a rejection and a withdrawal name the digest that was read, and the factory compares it.
- Right before it sends, the desk compares what the confirmation showed with what is known then, and nothing can come between the two. The source gets what was shown, never something newer.
- One question at a time is open for each request, whatever page asks. After a failed one there is none.
- `resume` and `cancel` name the revision and the stopped run that were shown. The item is read again right before, and one that differs is refused here, as `notAsShown`. The factory compares the revision once more. A run that changes without another revision, between that last look and the factory, is noticed only by a resume, which names the run.
- `start` names the revision of the text that was read: title, description and comments. The factory compares it when it takes the ticket, and one that differs is refused. The desk then asks again and says what is different. What only the queue knows, such as the priority and what the ticket waits for, is compared here with an answer that can be a minute old. A factory that doesn't offer `GetTicket` would start any text, so no start is offered for it.

An approval from before a new start of the app is known by its note. After the owner's OK the desk keeps the way to it, until a card says that it can't be taken back. When the app ends after that OK, this way is lost, and only the terminal can take it back.

Text from outside (a review, a line of a change) is shown as plain text: `Text(verbatim:)`. A title is shown only by `OutsideTitleView`, in quotation marks and with its source, which a list of tickets leaves to VoiceOver, so that it can't pass for a statement of the factory. The page of a ticket may lead only to `desk.link(to: ticket)`. A "Try again" calls `desk.refresh()`: a refused queue hides the board, too, and is then asked as well.

## Run

Open `Factory.xcodeproj` and run `FactoryMac` or `FactoryPhone`. The scheme's launch argument `-scenario <name>` chooses a scenario from `Scenario.swift`. Without the argument the app asks for the address of a real factory and for a login. Make one for each device in the engine's checkout on the machine of the factory, with its `FACTORY_LOGIN_ROOT` set:

```bash
node apps/api/src/main.ts login create mac --channel macos
node apps/api/src/main.ts login create phone --channel ios
```

Each prints its login once. The same command renews it after 30 days, and `login revoke phone` ends it. A login from before channels existed stays `api` until a new one is made, under another name: a renewal can't change it. A Mac app without a signing team can't keep the login, so it asks at each start.

The factory doesn't say whose login it is. So a command that was noted with an earlier login is taken over only when the factory gives the present login a receipt with the same digest of all that was sent. Without that the app says how many there are, and not what they are about, and refuses to send the same thing again. When no receipt can come any more, the owner can say that they have checked, and only the note of that one command goes. A sign-out removes the login and only the notes of the login that leaves, and so does a sign-in to another factory. The address and the mark of the login are stored before the login itself, so that it can always be found again. Once a sign-out has begun there is no way back to the screens: nothing is sent with that login any more, and nobody can sign in until all of it is gone. When something could not be removed, the app says so and offers to try again, and the next start tries it by itself. A login that the factory refuses stays until then, and the form to sign in says so and offers to sign out. Notes of anybody else are never removed. When a sign-in is cut off before its login is stored, and the next sign-out comes while the login of the one before can't be read, nobody can say whose notes those are, and they stay. All this holds when the app is ended at any moment. A power cut right after a change is different: the system writes settings to the disk a little later than the Keychain, so a login can then stay that the app no longer knows of. `login revoke` in the terminal ends it.

Without Xcode:

```bash
xcodebuild build -project Factory.xcodeproj -scheme FactoryMac -destination platform=macOS -derivedDataPath DerivedData
open DerivedData/Build/Products/Debug/FactoryMac.app --args -scenario answerLost
```

There is no signing team in the project. To run on a phone, set your own in Xcode and don't commit it.

## Test

```bash
swift test --package-path FactoryKit
swift build --package-path FactoryKit -c release --build-tests -Xswiftc -enable-testing
xcodebuild test -project Factory.xcodeproj -scheme FactoryPhone -destination 'platform=iOS Simulator,name=iPhone 17'
```

`Mac/Tests/ScreenChecks.swift` and `PhoneUITests/PhoneScreenChecks.swift` check the main screens of both apps: that what belongs there is there, has a name, is large enough to click or touch, can be read and isn't cut off. Add a new main screen to both lists. `swift test --package-path Mac --scratch-path .build/Mac` runs the first. Keep the scratch path: the app takes in all that lies in `Mac`, so what is built there breaks its build. With `CHECK_PICTURES=<folder>` it also keeps what it saw. Each test has a time limit. On the phone each audit of the system has one of a minute, too, and its time stands in the log; after a stall the app starts again and the audit runs once more. The third line runs the second with the other tests of the phone, and `check/iphone-check.py app` runs it alone on a simulator that it makes and deletes. CI keeps its pictures of each screen, in both looks, for a week as `phone-pictures`.

The second line only builds: a release has no made-up factory, and the tests have to do without it there. No test takes the mouse or the keyboard, reads a login or leaves this machine. With `FACTORY_TEST_API=<address>` the HTTP source is also read against a development API that runs there. With `FACTORY_TEST_ROOT=<checkout of the engine>`, its packages installed, the tests start that API themselves and send commands: a lost reply, a confirmation that is over, two devices at once.

`scripts/swift-test.py` stands for `swift test` and names the tests that are still running when nothing has happened for three minutes. CI uses it.

## Before a pull request

```bash
git ls-files -z '*.swift' ':!*/generated/*' ':!*/GeneratedTokens.swift' | xargs -0 swift format --in-place
node --test 'scripts/*.test.ts' && node scripts/public-text.ts
```

The first line formats the code as CI wants it. The second needs Node (`.nvmrc`) and holds references to private documents out of this public repository.

CI has two groups of app tests, `mac` and `ios`. The check that a merge needs is `ci-ok`; it covers them, lint and security. `mac` builds the Mac app and tests it and the shared code. `ios` builds the iPhone app once and tests it on three simulators and in one run inside the app. A change starts only the groups whose files it touches, so none, one or both: in its pull request, in the merge queue and on `main`. The queue and `main` leave out a touched group only if CI can see that it passed for exactly the same files; the job `changes` then says in which run. If CI can't tell what changed, both groups run. Once a week `main` runs both groups in any case.

A pull request gets into `main` only through the merge queue. Once `ci-ok` is green, the button "Merge when ready" on its page puts it there, or this command, with the full SHA of its latest commit:

```bash
gh api graphql -f id="$(gh pr view <number> --json id --jq .id)" -f head=<commit> -f query='
  mutation($id: ID!, $head: GitObjectID!) {
    enqueuePullRequest(input: {pullRequestId: $id, expectedHeadOid: $head}) { mergeQueueEntry { position } }
  }'
```

`gh pr merge` fails here, because it asks for auto-merge, which is off. The pull request may be behind `main`. The queue joins it with `main`, waits for `ci-ok` on the result and merges exactly that commit. If a check fails or the two don't fit together, GitHub takes the pull request out of the queue again, and it stays open.

## Open points

- **Requests for new projects** (`ListInstanceProjects`) are not shown yet, and nothing here reads them. When they are: `team_in_use` and `repository_in_use` can come without a project's name, because a login may not be allowed to see that project. Reading such an answer must not fail, and its text must read well without the name. The same list will also hold requests that change a project. So a row with a `requestId` can come without `repository` and `linearTeam`, always both or neither. Its problem can be `ticket_open`, `project_stopped` or `custom_profiles`, and can name a ticket (`problem.ticket`). A code that the app doesn't know gets a general sentence and never makes the list unreadable.

## Licence

[PolyForm Noncommercial 1.0.0](LICENSE). For commercial use see [COMMERCIAL.md](COMMERCIAL.md).
