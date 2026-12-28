# Sending reviewed tasks to a task manager over MCP

27 December 2026. Scope: sending tasks from GotIt's list to a task manager
through the Model Context Protocol (MCP), once a person has reviewed them.
Mindwtr is the first task manager. iPhone and iPad, iOS 27.3+.

## Summary

- **The app calls the task manager itself. No language model is involved in
  sending.** MCP is a way of calling a server's functions over HTTPS, and
  language models are only one kind of caller. A reviewed task already has a
  title, a person and dates, so code turns it into one request. What arrives is
  exactly what was reviewed.
- **Apple's Foundation Models framework has no MCP support of its own**, but the
  official MCP Swift SDK can hand a server's tools to Apple's model. That was
  measured and not chosen: with Mindwtr's add-a-task tool alone the model took
  14 to 31 seconds a task, changed fields the person had reviewed, and once
  tried to add a second task. Sending directly took about an eighth of a
  second. See [The options](#the-options).
- **Nothing leaves the device until a person marks a task reviewed.** Then the
  title, who it is for and its dates are sent, and, if chosen, the sentence it
  came from. No audio, no transcript and no unreviewed task is ever sent.
- **Encrypted on the way, and the token is in the keychain.** The app connects
  over `https` and nothing else. The access token is kept in the keychain,
  readable only while the device is unlocked, never copied to another device,
  and filed under the server it was entered for so that it cannot be sent to a
  different one.
- **A task is not lost and not sent twice.** It stays on the list until the
  task manager confirms it has it. If no answer comes back, Mindwtr is asked
  whether the task arrived before it is sent again.
- **Mindwtr can be run so that it only accepts new tasks.** Its server has an
  add-to-Inbox-only mode, and GotIt sends nothing that mode refuses. A leaked
  GotIt token could then add tasks to the Inbox and read tasks, and could not
  change or delete anything.
- **Another task manager is a small addition.** Each is a profile: which tool
  adds a task and how the fields map. A server with no profile can be set up
  by hand in the app, by choosing its tool and where each field goes.
- **Tested against the real Mindwtr server**, version 1.1.17, on this Mac
  behind a local HTTPS proxy, from the app's own code in the Simulator. Not yet
  tried on a device against a real deployment. See
  [Not yet verified](#not-yet-verified).

## What was asked for

Connect to a task manager through MCP and transfer tasks once they have been
reviewed. Start with Mindwtr's official MCP server and leave room for others.
Foundation models may not work with MCP directly, so find out and set out the
options. Everything secure and encrypted.

## What was found

### MCP does not need a language model

MCP is JSON-RPC carried over HTTPS. A server lists *tools*, each a named
function with a JSON Schema for its arguments, and a client calls them. The
protocol was designed so that a language model could choose the calls, but
nothing in it requires one. An app can be the client and decide for itself
which tool to call with what.

The current revision of the specification is 2026-07-28. It has no handshake
and no sessions: every request stands alone. Servers written against earlier
revisions, Mindwtr's among them, still expect a handshake first.

### Apple's Foundation Models framework

Read from the iOS 27.3 SDK's FoundationModels interface and Apple's WWDC26
material.

| Question | Finding |
|---|---|
| Does the framework speak MCP? | No. Nothing in the framework's interface, or in App Intents, mentions it. The one MCP mention in Apple's 2026 announcements is that Xcode 27 can bring in tools through it. |
| Can the on-device model call outside tools at all? | Yes, through the framework's own `Tool` protocol: a name, a description, a schema for the arguments and a function. A schema can be built at run time. |
| How much room is there? | 4,096 tokens on this Mac's model and 8,192 on the iPhone 17 Pro and iPad Pro (M4), for instructions, tool descriptions, the request and the answer together. |
| Can another model be used through the same code? | Yes, new in iOS 27. Anything that adopts the `LanguageModel` protocol can stand in for Apple's model. Apple says Anthropic and Google publish packages for Claude and Gemini. Apple's own Private Cloud Compute model has a 32,000-token context and needs an entitlement. |

### The MCP Swift SDK

The protocol's official Swift library reached version 1.0.0 on 16 December
2026 and is now one of the protocol's fully supported ("Tier 1") SDKs. Its
source was read at that tag.

| Question | Finding |
|---|---|
| Does it run in an iOS app? | Yes, iOS 18 and later, with Swift 6.2.3 tools (Xcode 26.2 or later). It can only reach servers over HTTP. An iOS app cannot start a server as a subprocess, which is how desktop clients usually run them. |
| Which revisions of the protocol? | 2026-07-28 by default. It tries that first and falls back to the handshake of 2025-11-25 and earlier, which is what happened with Mindwtr. |
| Does it bridge to Foundation Models? | Yes. `Client.listLanguageModelTools(approval:)` turns each of a server's tools into a Foundation Models tool, with a hook that is asked before each call. |
| Sign-in | A static token is added as a header. OAuth 2.1 is built in: discovery, PKCE, token refresh, and token storage in the keychain. The app supplies the browser step. |
| Redirects | An `Authorization` header is not carried to another origin when a server redirects. |
| What it brings with it | Four packages are built into the app with it: Apple's swift-system, swift-log and swift-crypto, and Yams, a YAML parser. Four more are fetched and not built in, because only the SDK's examples or other platforms use them: swift-nio, swift-atomics, swift-collections and swift-asn1. |

### Mindwtr's server

Mindwtr's official server is `mindwtr-mcp`, an npm package. Read from its
source and documentation, and then tried: version 1.1.17 was run on this Mac
against a database made for the purpose.

| Question | Finding |
|---|---|
| How is it reached? | By default it is started by a desktop client as a subprocess. Run with `--http` it also serves `POST /mcp`, on `127.0.0.1:8722` unless told otherwise. |
| Is there a hosted service? | No. It runs on a computer that has Mindwtr's database, its desktop app, or a self-hosted Mindwtr Cloud. Mindwtr's phone apps do not host it. |
| Sign-in | A bearer token of at least 16 characters, required in HTTP mode. A wrong token gets a 401, and more than 30 wrong tries a minute get a 429 with a time to retry after. There is one token per server, and no OAuth. |
| Encryption | None of its own. Its documentation says to put a reverse proxy such as Caddy or nginx in front for HTTPS before exposing it beyond the computer it runs on. |
| What may a client do? | Read only, by default. `--write` allows everything. `--write=inbox` allows one change: adding a task to the Inbox. It then refuses a task that names a status, project, section or area, and offers no tool that changes or deletes anything. Seen: 12 tools listed in that mode, 11 of them for reading. |
| Which protocol revision? | 2025-11-25, without sessions. Each request is answered on its own. |
| What does adding a task return? | The new task as JSON text, with its `id`. A failure is a result marked as an error, carrying a message and sometimes a code such as `read_only`. |
| Can a repeat be told from a new task? | Only when the server is reaching Mindwtr's desktop app through its Local API, where an `idempotencyKey` is remembered for seven days. Not with a database or Mindwtr Cloud behind it. |

## The options

| Option | What it is | For | Against |
|---|---|---|---|
| **The app calls MCP itself.** Chosen | Code builds one request from the reviewed task | Exact, quick, works without Apple Intelligence and in the background. Nothing a server says is ever read by a model | Each task manager needs a profile, or a mapping set up by hand |
| The on-device model calls it | The SDK's bridge gives the server's tools to Apple's model, which composes the request | Any server, with no profile | Slow, uses most of the model's context, and changed what had been reviewed. Details below |
| A model in the cloud calls it | The same, with Claude, Gemini or Apple's Private Cloud Compute through iOS 27's `LanguageModel` protocol | Any server, long tool lists | Task text and quotes from the transcript go to a third party, or to Apple's cloud. Needs an account and key, or an entitlement. Not tried |
| The app calls it, and a model helps set up | Sending as chosen. For a server with no profile, the model proposes the mapping once and a person confirms it | No profile needed, and sending stays exact | More to build. The app now guesses the mapping from the names a server uses, and a person corrects it. A model could replace the guess later |

### What the on-device model did when given the tool

One run, in the Simulator, which uses this Mac's model (AFM 3 Core, 4,096-token
context), against the test server in its add-to-Inbox-only mode. A temporary
probe, not kept in the repository, used the SDK's bridge. Greedy sampling.

| Measurement | Result |
|---|---|
| Tools the bridge could convert | All 12 |
| Size of all 12 tool descriptions | 3,279 tokens: 80% of this model's context, and 40% of an iPhone's |
| Size of the add-a-task tool alone | 2,087 tokens |
| A task given field by field, with only that tool offered | 13.8, 20.0 and 30.9 seconds for three tasks |
| A task sent directly, for comparison | About 0.13 seconds, including connecting and listing the tools |

What it sent for those three tasks, each given as labelled fields with the
instruction to copy them exactly:

- **"Assigned to: nobody"** became a task assigned to a person called
  "nobody".
- **A start date of `2027-01-04`** became `2027-01-04T00:00:00Z`: midnight in
  London, which is still the 3rd anywhere in the Americas.
- **The notes were rewritten.** The quotation marks and "Heard 27 Dec 2026 at
  14:05" were dropped from one.
- **Fields nobody asked for were added**: a task mode, a reminder policy and a
  reminder lead time.
- **It asked to add a second task.** After adding the task assigned to Priya,
  it tried to add the same task again assigned to Dana, who is only mentioned
  in the title. The probe's approval hook turned that away.
- The third task, a bare title, was sent correctly.

In an earlier run the hook refused every call. The model kept asking until the
context overflowed, after 178 seconds.

The model was not at fault in any unusual way. This is what choosing arguments
by reading a 2,000-token schema looks like at this size of model. For a task a
person has just checked, any of it is a step backwards.

## What was built

```
Tasks tab ── mark as reviewed ──▶ TaskItem.reviewedAt
                                        │
                                        ▼
                         TaskSendingCoordinator   one task at a time, in review order
                                        │         saves "on its way" before sending
                                        ▼
                              ServerTaskSender    connect, list tools, build one request
                                 │          │
              TaskManagerProfile ┘          └ TaskManagerConnector
        (Mindwtr, or a mapping)               (MCPConnector: the SDK, over https)
                                                        │
                                                        ▼
                                              the task manager's server
```

- **Reviewing.** Tasks start under To Review. A task is marked reviewed with a
  swipe, or with a switch when it is opened, and that can be taken back until
  it has gone. The list then shows Reviewed, Sent and Done, and each reviewed
  task says where it has got to: waiting, sending, sent, not sent and why, or
  in doubt.
- **Connecting.** The Task Manager button on the Tasks tab opens the
  connection: which kind, the address, the token. Connect asks the server what
  it offers and checks that it is what it should be before anything is saved.
  To change the address or the token, disconnect and connect again.
- **Sending** is automatic once a task is reviewed. It can be switched to wait
  for a Send button instead.
- **The profile** (`TaskManagerProfile`) is plain code. It reads the server's
  list of tools and builds one request. It never talks to the server.
- **The connector** (`TaskManagerConnector`) is the only thing that touches the
  network. `MCPConnector` is the only file that imports the SDK. Previews and
  tests use stand-ins.

### What Mindwtr is sent

| From the task | Argument of `mindwtr_add_task` |
|---|---|
| Title | `title`. Over 500 characters, it is cut, and the whole of it goes in the notes |
| Assigned to, unless it is "Me" or empty | `assignedTo` |
| Start date | `startTime`, as a day: `2027-01-04` |
| Due date | `dueDate`, as a day |
| The sentence it came from and when it was heard, if chosen | `description` |
| A key that is the same for every try | `idempotencyKey`, only when the server lists it |

Nothing else. No status, project or area, so the task lands in the Inbox and
the server's add-to-Inbox-only mode accepts it. If an older server does not
list one of these arguments, that fact is written into the notes instead of
being sent where it would be refused.

### Nothing lost, nothing twice

- A reviewed task stays under Reviewed until the server answers that it has
  it. Only then is it marked sent, with the id the server gave it.
- Before a request goes out, the task is saved as being on its way. If the app
  is closed before the answer, the next launch knows the task is in doubt.
- **What kind of failure it was decides what happens next.**

| What happened | What it means | What the app does |
|---|---|---|
| No network, no such host, a certificate the device does not trust | The request never left | Tries again: after 10 seconds, doubling to 15 minutes, and at once when the network returns or the app comes forward |
| The server says 429 | Too many requests | Waits as long as the server asked |
| The server says 401 or 403 | The token is wrong | Stops, says so, and does not ask again until the task manager has been connected again |
| The wrong server, a read-only server, a missing tool | Set up wrong | Stops and says why. Tries again when the app comes forward |
| The server says it will not take this task | Something about the task | Sets that task aside with the server's reason, and carries on with the others. Changing the task sends it again |
| A timeout, a dropped connection, a 5xx | **The task may or may not have been added** | Mindwtr is asked for what it was given lately. If the task is there, it is marked sent. If not, it is sent again |

- For Mindwtr the check lists the 50 newest tasks, wherever they have been
  filed since, and looks for one with the same title, notes and due date made
  no earlier than two minutes before the first try.
- A server set up by hand cannot be asked. A task in doubt there waits for the
  person, who can send it again or say it arrived.
- A task ticked off before it went is not sent.

## Security

| What could go wrong | What prevents it | Checked by |
|---|---|---|
| Tasks or the token read on the network | `https` only. An address that is not `https` is not accepted, and is not read back if one is found saved. App Transport Security is left as the system ships it, with no exceptions, so the connection is TLS 1.2 or later to a server whose certificate the device trusts | `ServerAddressTests`, `ConnectionFailureTests`, the UI test that tries an `http` address |
| The token read from the device | Kept in the keychain and nowhere else: not in settings, not in the task store, not in logs. Readable only while the device is unlocked. Marked for this device only, so it is not in iCloud Keychain and is not restored to another device | `KeychainSecretStoreTests` reads the attributes back from the keychain. `TaskManagerSettingsTests` checks what is saved outside it |
| The token sent to the wrong server | It is filed under the server's scheme, host and port. Looking it up for any other address finds nothing, even if the saved address has been changed. A redirect to another origin does not carry it | `TaskManagerSettingsTests`, and the SDK's redirect rules |
| Something sent that was not agreed to | Only reviewed tasks are sent, and only the fields listed above. The quote is a choice. The Task Manager screen says what is sent | `TaskSendingCoordinatorTests`, `OutgoingTaskTests`, `MindwtrProfileTests` |
| A server steering the app (prompt injection) | No model reads anything a server sends. Its answers are read for an id and an error message. Its descriptions of its tools are shown to the person setting up a mapping. Both are shown as plain text, cut to length | By construction. `MindwtrProfileTests` covers the cutting |
| A server getting the app to do more than add a task | The app calls the tool the profile names and, for Mindwtr, the tool that lists tasks. It never calls a tool because a server suggested it, and it answers no questions from a server | `TaskSenderTests` |
| A leaked token used against the task manager | Run Mindwtr's server with `--write=inbox`. The token can then add to the Inbox and read, and nothing else | The live test ran against a server in that mode |
| Traces left on the device | The connection keeps no cookies, cache or saved credentials | `ConnectionFailureTests` |
| A tampered copy of the SDK or of what it depends on | The SDK is held to exactly 1.0.0, and every package to the commit in `Package.resolved`, which is checked in | See [Dependencies](#dependencies) |

What is stored, and how:

| What | Where | Protection |
|---|---|---|
| Access token | Keychain | Encrypted by the system. Available only while unlocked. This device only |
| Server address and choices | App settings | As the rest of the app's files, below |
| Tasks, including whether each was sent and its id on the server | The task store | Encrypted by iOS under the device's passcode, when one is set. Available after the first unlock since the device was started |
| Transcripts | Text files | The same |

The last two are as they were before this work. The stricter setting, where
files can only be read while the device is unlocked, would stop transcription
from saving words with the screen locked, which is what the app is for.

Not done, and why:

- **Pinning the server's certificate.** Certificates from the usual
  authorities are renewed every few weeks, often with a new key, so a pin
  would break a working connection regularly. The system's own checks apply.
- **A plain `http` exception for servers on the local network.** A real
  certificate is easy to come by, and "encrypted, always" is simpler to trust
  than "encrypted, except".

## Setting up Mindwtr

GotIt needs an `https` address that the device can reach and whose certificate
it trusts. Mindwtr provides the server and leaves the HTTPS to a proxy.

1. On the computer that has Mindwtr's data, run the server so that it only
   takes new tasks, with a token of its own:

   ```sh
   export MINDWTR_MCP_HTTP_TOKEN=$(openssl rand -hex 32)
   npx --allow-scripts=better-sqlite3 -y mindwtr-mcp --http --write=inbox --db "/path/to/mindwtr.db"
   ```

   The token goes in the environment so that it is not on the command line. A
   server that Claude or another assistant already uses with full `--write`
   works too. A second one for GotIt, on another port with `--write=inbox` and
   another token, keeps what GotIt's token can do to a minimum.
2. Put an HTTPS reverse proxy in front of it, as Mindwtr's documentation says:
   Caddy or nginx, with a certificate from a public authority. The address the
   proxy answers on is what goes into GotIt, with `/mcp` on the end.
3. In GotIt: Tasks, then the Task Manager button. Choose Mindwtr, enter the
   address and the token, and Connect.

## Adding another task manager

- **In the app, with no code.** Choose Another Server, enter the address and a
  token if it wants one, and Connect. GotIt lists the server's tools, guesses
  which adds a task and where the title, notes, dates and assignee go, and
  shows the guess to be corrected. A field with nowhere of its own is written
  into the notes.
- **In code, as a profile.** Add a case to `TaskManagerConnection.Kind` and a
  type that conforms to `TaskManagerProfile`. `MindwtrProfile` is about a
  hundred lines. A profile can also say how to ask the server whether a task
  arrived, which is what lets a task in doubt settle itself.
- **Something that is not MCP at all** would be another `TaskManagerConnector`.
  Nothing above it knows which protocol is underneath.

## Dependencies

The app had none before this. It now has the MCP Swift SDK, and through it
swift-system, swift-log, swift-crypto and Yams.

- `project.yml` holds the SDK to exactly 1.0.0.
- `GotIt.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`
  is checked in, though the rest of the generated project is not. It records
  the commit of every package, so a build cannot quietly pick up different
  code. XcodeGen leaves it in place.
- To move to a newer SDK, change the version in `project.yml`, let Xcode
  resolve, and review the change to `Package.resolved` like any other.

The alternative was a client written in the app: no dependencies, and a few
hundred lines for a token and one tool call. The SDK was chosen because it is
tested against the protocol's conformance suite, it already handles both the
old handshake and the new revision, and its OAuth is what other task managers
will need.

## Known limits

- **One way, once.** A task is sent as it stood when it went. Later changes
  in GotIt stay in GotIt, and finishing it in Mindwtr does not tick it off
  here.
- **One task manager at a time.**
- **A token or nothing.** Servers that sign in with OAuth cannot be connected
  yet. The SDK has the protocol. The app would need the browser step and
  somewhere to register itself.
- **"Me" is not sent as a person.** A task for whoever was speaking arrives
  unassigned.
- **A task assigned to someone else still lands in the Inbox**, not under
  Waiting, because the add-to-Inbox-only mode does not let a task choose its
  status.
- **Dates are days.** There is no time of day to send.
- **With the device locked, sending waits.** The token cannot be read until
  it is unlocked.
- **The check for a task in doubt has edges.** It looks at Mindwtr's 50
  newest tasks and trusts the two clocks to agree within two minutes. A task
  that arrived and was then retitled in Mindwtr before the check would be sent
  again.
- **Restoring a backup to a new device** brings the task list and the server's
  address, and not the token. The app says the token is missing and asks for
  the task manager to be connected again.
- **Tasks saved before this build** all start under To Review.

## Not yet verified

1. **A real device against a real deployment.** Everything live ran in the
   Simulator, against a server on this Mac behind a local proxy with a
   certificate made for the test. A public certificate, a real proxy and a
   phone on mobile data have not been tried.
2. **Mindwtr with its desktop app or Mindwtr Cloud behind the server.** Only
   a database was tried. The `idempotencyKey` path that the desktop app
   offers is covered by tests with a stand-in.
3. **Sending in the background and with the screen locked**, on a device.
   The rules are covered by tests with a stand-in for the keychain.
4. **The network going away and coming back** on a device. The delays are
   tested. The jump to "try now" when the network returns is not.
5. **A second kind of server, live.** The mapping is tested against tool
   lists made up for the purpose, and the screen for choosing one has no UI
   test.
6. **The keychain's protection on a device.** The test reads the attributes
   back in the Simulator.

## How to repeat the live test

```sh
# A Mindwtr server that only takes new tasks, with a database made for the purpose.
mkdir /tmp/mindwtr-test && cd /tmp/mindwtr-test
echo '{"tasks":[],"projects":[],"sections":[],"areas":[],"settings":{}}' > data.json
export MINDWTR_MCP_HTTP_TOKEN=$(openssl rand -hex 32)
npx --allow-scripts=better-sqlite3 -y mindwtr-mcp@1.1.17 --db "$PWD/mindwtr.db" --http --http-port 18722 --write=inbox &

# An https front for it: a certificate for localhost, signed by an authority made for the test.
# That authority's key is deleted straight away, so that it can sign nothing else.
printf '[req]\ndistinguished_name=dn\nprompt=no\n[dn]\nCN=localhost\n[ext]\nsubjectAltName=DNS:localhost,IP:127.0.0.1\nextendedKeyUsage=serverAuth\nbasicConstraints=CA:FALSE\n' > san.cnf
openssl req -x509 -newkey rsa:2048 -nodes -keyout ca.key -out ca.pem -days 30 -subj "/CN=GotIt local test CA" \
  -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign,cRLSign"
openssl req -newkey rsa:2048 -nodes -keyout server.key -out server.csr -config san.cnf
openssl x509 -req -in server.csr -CA ca.pem -CAkey ca.key -CAcreateserial -out server.pem -days 30 -extfile san.cnf -extensions ext
rm ca.key
node /path/to/gotit/Scripts/https-proxy.mjs server.pem server.key 18743 18722 &
xcrun simctl keychain booted add-root-cert ca.pem   # the Simulator now trusts it, and only the Simulator

# The app's own sending code, in the Simulator, against that server. Run from the repository.
TEST_RUNNER_GOTIT_MCP_URL=https://localhost:18743/mcp TEST_RUNNER_GOTIT_MCP_TOKEN=$MINDWTR_MCP_HTTP_TOKEN \
  xcodebuild test -project GotIt.xcodeproj -scheme GotIt \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -only-testing:GotItTests/LiveTaskManagerTests
```

The test adds a task, sends it a second time as if the first answer had been
lost and checks that the server still has one copy, tries a wrong token, and
tries a task the server will not take. It prints its figures on lines that
begin `MEASURE`. Without the two variables it is skipped.

## Sources

Read directly:

- The iOS 27.3 SDK's FoundationModels and SwiftData interfaces.
- The MCP Swift SDK at 1.0.0:
  <https://github.com/modelcontextprotocol/swift-sdk>, including its
  Foundation Models guide, client transport, redirect rules and dependency
  policy.
- Mindwtr's MCP server at 1.1.17:
  <https://github.com/dongdongbh/Mindwtr/tree/main/apps/mcp-server>.

From a research pass on 27 December 2026:

- The MCP specification, revision 2026-07-28: its changelog, transport,
  authorization, security best practices and tools pages, from
  <https://modelcontextprotocol.io/specification/latest>.
- The MCP blog on the Swift SDK:
  <https://blog.modelcontextprotocol.io/posts/swift-sdk-tier-1/>.
- Mindwtr's documentation: <https://docs.mindwtr.app/power-users/mcp>.
- Apple, on Foundation Models in iOS 27:
  <https://developer.apple.com/documentation/updates/foundationmodels>,
  <https://developer.apple.com/videos/play/wwdc2026/241/>,
  <https://developer.apple.com/wwdc26/guides/ios/> and
  <https://www.apple.com/newsroom/2026/06/apple-aids-app-development-with-new-intelligence-frameworks-and-advanced-tools/>.
  Apple's reference pages for `Tool` and `DynamicGenerationSchema` would not
  load, so those were read from the SDK instead.
