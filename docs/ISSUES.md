# Test pass, 2026-12-27

Everything found while testing goes here first. Fixing starts when testing is done.

How to read it: **Seen** = happened in the running app. **Read** = found in the code, to be confirmed when fixing.
Status: open, fixed (with how it was checked), or won't fix (with why).

| # | Where | What is wrong | Found by | Status |
|---|---|---|---|---|
| 1 | Quitting | The agents' hidden Chrome keeps running after SquadDive quits | Seen | fixed |
| 2 | Widgets | A widget that needs a sign-in (Linear, Alpha Vantage): the agent opens the browser by itself and waits for minutes. Nothing is on the Board meanwhile, and no button to connect | Seen | fixed |
| 3 | Widgets | After connecting from a widget's button, the widget does not fill itself; the agent adds a second button ("Load my mail") for that | Seen | fixed |
| 4 | Widgets | A service whose page has to be opened first (key, own app): the widget refreshes right away, fails, and is not tried again once it is connected. The lead agent gets a "carry on" about nothing instead | Read | fixed |
| 5 | Widgets | An API that only takes a key: there is no button to enter one, and a widget's script or web address can't use a key from the vault | Read | fixed |
| 6 | Widgets | "Install" on a widget doesn't refresh it afterwards | Read | fixed |
| 7 | Widgets | When a service is connected anywhere else (Connectors, a chat), widgets that waited for it stay empty until their next turn, or for good | Read | fixed |
| 8 | Widgets | NewsAPI (key only): the widget shows an error and the user is told to go to Settings, type an exact name and allow shell use | Seen | fixed |
| 9 | Widgets | An expired GitHub login on a widget sends the user to Terminal, with no button on the widget | Seen | fixed |
| 10 | Widgets | A custom page on the Board can't remember anything (ticks, a count): it starts over after every redraw or restart | Seen | fixed |
| 11 | Widgets | A custom page can't get fresh data from its source without being rebuilt as a whole | Read | fixed |
| 12 | Approvals | With two agents waiting, ⌥↩ or ⌥⎋ answers the first in line, not the card on screen: something unread can be approved | Read | fixed |
| 13 | Approvals | "Needs your OK" from a scheduled task opens the main chat, which has no such question; only Tasks can answer it, and writing there can overwrite the talk | Read | fixed |
| 14 | Files | "Open Chat" on a file from a group or a scheduled task replaces the agent's main talk; nothing happens when the agent is gone | Read | fixed |
| 15 | Groups | An agent that was removed keeps working and writing in its groups | Read | fixed |
| 16 | Undo | Undoing an older reply overwrites newer edits without a word, and can't be retried when a part failed | Read | fixed |
| 17 | Undo | What couldn't be restored is never shown, and the button can stay | Read, seen | fixed |
| 18 | Approvals | A scheduled task that needs an OK shows no pill while that agent's chat is in front | Read | fixed |
| 19 | Offers | After allowing Automation, Full Disk or Microphone, the agent never carries on, though it said it would | Read | fixed |
| 20 | Offers | A sign-in button that failed stays used up, so it can't be tried again | Read | fixed |
| 21 | Groups | Buttons a member offers vanish when it finishes | Read | fixed |
| 22 | Chat | "Keep going until it's done" is dropped silently when the agent is busy | Read | fixed |
| 23 | Canvas | A file shown again after a change keeps its old contents | Read | fixed |
| 24 | Rail | With more than 12 groups, the older ones can't be reached | Read | fixed |
| 25 | Groups | A group deleted while it works can come back after a restart | Read | fixed |
| 26 | Rail | Carrying an agent onto a group can land on the wrong one after the list moved | Read | fixed |
| 27 | Rail | Deleting the group last looked at leaves Chat with nothing selected | Read | fixed |
| 28 | Chat | "Start Fresh" acts on the wrong chat from a group, shows no sign that it worked, and is forgotten after a restart | Read | fixed |
| 29 | Chat | Older chats can't be reached when the loaded ones don't fill the window | Read | fixed |
| 30 | Chat | The cost under a reply is the running total, not that reply's | Read | fixed |
| 31 | Chat | A message starting with an agent's name ("Juno: …") shows as sent by that agent | Read | fixed |
| 32 | Agent details | Choices for an agent from a plugin are dropped | Read | fixed |
| 33 | Agent details | "Forget this" on a rule can cut the start off a longer one | Read | fixed |
| 34 | Menus | File › New Task only opens Tasks, without the form | Read | fixed |
| 35 | Menus | "About This Agent" does nothing in a group | Read | fixed |
| 36 | Offers | An offer in an earlier talk stays live after use, so a widget can be added twice | Read | fixed |
| 37 | Background | A helper started from a group opens the agent's own chat | Read | fixed |
| 38 | Chat | ⌘1 doesn't mark a chat as read, and unread marks are lost after a restart | Read | fixed |
| 39 | Chat | A file with a space in its path gets no Open button | Read | fixed |
| 40 | Chat | Clicking a file that was deleted does nothing | Read | fixed |
| 41 | Viewers | Dates in a spreadsheet show as numbers | Read | fixed |
| 42 | Viewers | Find in a PDF: the count sticks, no word when there is no match, clearing leaves the marks | Read | fixed |
| 43 | Viewers | Pages made by an agent: alerts, file choosers and downloads do nothing | Read | fixed |
| 44 | Viewers | mkv, webm and avi open to nothing, without a word | Read | fixed |
| 45 | Viewers | A very large JSON or log file freezes the window | Read | fixed |
| 46 | Start | All chats are read on the main thread, twice | Read | fixed |
| 47 | Chat | A web link dropped on a chat is accepted and ignored | Read | fixed |
| 48 | Stop | Stopping an agent leaves its shell command running for up to 10 minutes | Read | fixed |
| 49 | Routines | A routine types and clicks without checking that its app came to the front, so text can land in the user's app | Read | fixed |
| 50 | Stop | Esc Esc doesn't stop scripted typing, groups, tasks, Board work or runs started from outside | Read | fixed |
| 51 | Watch and learn | "Try it" on a taught routine can't be stopped | Read | fixed |
| 52 | Notices | Notices ("Scheduled…", "Which one?", a reminder) are lost while that agent is busy | Read | fixed |
| 53 | Notices | Background mode hides answers to what the user just did | Read | fixed |
| 54 | Browser | Work in the user's own browser runs on the main thread: the app can freeze for up to 20 s | Read | fixed |
| 55 | Recording | Quitting while recording leaves an unfinished film | Read | fixed |
| 56 | Recording | Stopping twice can leave an agent waiting for ever | Read | fixed |
| 57 | Recording | A recording that fails keeps counting | Read | fixed |
| 58 | Recording | Two starts close together lose the first one, which keeps recording | Read | fixed |
| 59 | Agents' browser | After a restart, "show the browser" says it did but nothing appears | Read | fixed |
| 60 | Agents' browser | Showing it while another agent uses it drops that agent's page | Read | fixed |
| 61 | Command bar | /daily 9:30pm becomes 9:00 in the morning, 25:99 is taken, /every 0m runs every minute | Read | fixed |
| 62 | Command bar | A command it can't read loses what was typed, without a word | Read | fixed |
| 63 | Talk | "Talk to Maya" from the menu doesn't say who it is for; the lead agent may get it | Read | fixed |
| 64 | Routines | Changes made to a routine while it runs are overwritten, and a deleted one comes back | Read | fixed |
| 65 | Menus | Settings, Board, Chat and others do nothing until the window has been opened once | Read | fixed |
| 66 | Menus | With no Dock icon, ⌘V, ⌘C and ⌘A don't work in the command bar before the window was opened | Read | fixed |
| 67 | Dock | Hidden at an edge between two displays, it jumps to the other one | Read | fixed |
| 68 | Dock | Its display isn't remembered, and it isn't placed again when a display goes away | Read | fixed |
| 69 | Dock | "Hide at the edge" only starts after the pointer has been there; it does nothing when the dock floats | Read | fixed |
| 70 | Dock | ⌃⌥D while the window is in front hides the dock for later without a sign | Read | fixed |
| 71 | Pills | Clicking a pill can open another talk of the same agent | Read | fixed |
| 72 | Groups by voice | "Empty the group and put Maya in it" ends with the old members back | Read | fixed |
| 73 | Drop | An agent dropped on a browser window can get another page | Read | fixed |
| 74 | Drop | Dragging over a slow Finder or browser window stutters | Read | fixed |
| 75 | Browser | An agent opening a tab in the user's browser brings it to the front | Read | fixed |
| 76 | Routines | A routine that fails keeps its app in front | Read | fixed |
| 77 | Links | squaddive://open shows the command bar and empties its draft | Read | fixed |
| 78 | Links | A squaddive://ask link that starts the app can be lost | Read | fixed |
| 79 | Docs | Shortcuts in FEATURES.md and in the app don't match | Read | fixed |
| 80 | Shortcuts | ⌘↩ is listed but nothing answers it | Read | fixed |
| 81 | Agents' browser | The part of an address after # is lost in a new tab | Read | fixed |
| 82 | Dock | "Stop Maya" stops only one of several jobs | Read | fixed |
| 83 | Dock | "Open folder" for an agent from a plugin opens nothing | Read | fixed |
| 84 | Watch and learn | What an agent does meanwhile is recorded as the user's steps | Read | fixed |
| 85 | Settings | A port above 65535 crashes the app, and again at every start | Read | fixed |
| 86 | Safety | With "Ask before…" on, many commands that change things run without asking | Read | fixed |
| 87 | Personal index | Switched off, it still answers searches, and an agent can index again | Read | fixed |
| 88 | First run | "Go through setup again" and Skip erases age, gender and place | Read | fixed |
| 89 | Vault | Adding a name that exists replaces the old secret without a word | Read | fixed |
| 90 | Voice | With Conversation mode off, talking during a spoken reply still counts as a request | Read | fixed |
| 91 | Chat | /undo, /new, /task and others typed in a chat go to the model as text | Read | fixed |
| 92 | Away | After "I'm out", approvals keep going to the phone when the user is back | Read | fixed |
| 93 | Settings | A briefing time like "8am" is saved and the briefing never comes | Read | fixed |
| 94 | Settings | The Background mode switch doesn't move | Read, seen | fixed |
| 95 | Tasks | "Mark done" on a repeating task does nothing | Read | fixed |
| 96 | Tasks | A repeating task that is resumed runs at once | Read | fixed |
| 97 | People | A deleted person stays in what agents know | Read | fixed |
| 98 | Settings | Anthropic and OpenAI keys are stored unchecked, errors aren't shown, and they can't be removed | Read | fixed |
| 99 | Settings | With only an OpenAI key, the default model stays on Claude | Read | fixed |
| 100 | First run | The step about you never comes back when setup is left there | Read | fixed |
| 101 | People | Cancel after choosing a picture keeps the changes | Read | fixed |
| 102 | Local server | A port in use shows as "Listening" | Read | fixed |
| 103 | Telegram | One error from Telegram ends the connection for good | Read | fixed |
| 104 | Telegram | Switched off, it still shows a warning | Read | fixed |
| 105 | Local server | The tunnel replaces the user's own address, leaves dead ones, and stays open after quitting | Read | fixed |
| 106 | Local server | A webhook with a name in use is ignored without a word | Read | fixed |
| 107 | Watches | Removing a watch while one is checked can crash or change the wrong one | Read | fixed |
| 108 | Voices | "The voice above" isn't on that page | Read | fixed |
| 109 | First run | Skip doesn't cancel "Use my location" | Read | fixed |
| 110 | Tasks | Repeat on weekdays with no day chosen repeats daily | Read | fixed |
| 111 | Tasks | Reopening one's own to-do gives it to the lead agent | Read | fixed |
| 112 | Tasks | The menu of a running task has entries that do nothing or are overwritten | Read | fixed |
| 113 | Settings | A key pasted while .env has one looks stored but isn't used | Read | fixed |
| 114 | Memory | Restoring an old backup keeps the newer graph | Read | fixed |
| 115 | Usage | "Raw log" opens a file that isn't there yet | Read | fixed |
| 116 | First run | Closing "New agent" right after the voice lesson can still add the agent | Read | fixed |
| 117 | Stop | After Stop, queued tools still run and the agent can stay "busy" with nothing going on, so messages go unread | Read | fixed |
| 118 | Stop | A helper that was stopped wakes the agent it worked for into a new paid run; stopping the lead leaves its helpers running | Read | fixed |
| 119 | Stop | Esc Esc during a group round can still start the lead's round-up | Read | fixed |
| 120 | Live | "Stop" only silences the voice, "cancel" stops only the lead, "Maya, stop" is taken as a task | Read | fixed |
| 121 | Tasks | A scheduled task cut off by quitting starts again from the beginning, at any time later | Read | fixed |
| 122 | Restart | After a crash everything resumes in the main chat; a second run of the same agent, group work and phone replies are lost | Read | fixed |
| 123 | Cost | Tidying memory repeats every 10 minutes, paid, when its answer can't be read | Read | fixed |
| 124 | Cost | Memory and corrections keep spending after the budget is reached | Read | fixed |
| 125 | Voice | "Hey Nova", a pause and a long request is ignored: it has to be finished within 8 s | Read | fixed |
| 126 | Voice | A request by wake word is cut at 12 s and sent half done | Read | fixed |
| 127 | Watches | Clicking the notification of a watch runs what it already did, always as the lead | Read | fixed |
| 128 | Briefings | A briefing that fails offline counts as done, and its error text is read out as the briefing | Read | fixed |
| 129 | Mail | New mail is marked as seen before the model answered, so it is never sorted when that fails | Read | fixed |
| 130 | Safety | With "Ask before…" on, a routine's clicks on Send or Delete and its scripts never ask | Read | fixed |
| 131 | Models | A very long chat on an OpenAI key is never shortened and ends in an error | Read | fixed |
| 132 | Watch and learn | "Done, call it …" while the agent is busy doesn't end the recording | Read | fixed |
| 133 | Goals | A goal that couldn't be verified still ends as done or "Verified" | Read | fixed |
| 134 | Voice | "Hey Maya" right after a reply is dropped, and so is what follows | Read | fixed |
| 135 | Voice | Without a wake word, the time to answer runs out in the middle of the task, not after the answer | Read | fixed |
| 136 | Voice | "Cancel" or "stop everything" stops only one of several agents | Read | fixed |
| 137 | Voice | Unplugging headphones during a reply can silence all later speech | Read | fixed |
| 138 | Voice | Long spoken replies end in the middle of a word | Read | fixed |
| 139 | Voice | Push to talk while Live is on handles the same words twice | Read | fixed |
| 140 | Voice | Voice training ends as a success when nothing could be saved | Read | fixed |
| 141 | Voice | Apple's recogniser downloads but isn't chosen | Read | fixed |
| 142 | Voice | The Qwen engine can wait for ever | Read | fixed |
| 143 | Voice | "Answer only the voices it knows" isn't used in Live | Read | fixed |
| 144 | Cost | Listening and speaking with Gemini isn't counted | Read | fixed |
| 145 | Briefings | The morning briefing doesn't wait for the user to be back | Read | fixed |
| 146 | Tasks | A new time given while a task runs is wiped | Read | fixed |
| 147 | Reminders | A reminder missed by more than an hour of sleep is dropped silently | Read | fixed |
| 148 | Reminders | Snoozing a repeating alarm moves all later ones | Read | fixed |
| 149 | Reminders | After renaming an agent, its reminders run as the lead | Read | fixed |
| 150 | Cost | Results of helpers that were waited for arrive twice, with an extra paid run | Read | fixed |
| 151 | Background | Waiting until a time without a zone reads it as GMT; "5pm" fires at once | Read | fixed |
| 152 | Command bar | /undo undoes the last talk's work, not the latest action | Read | fixed |
| 153 | Command bar | A file attached to /goal or a skill is dropped | Read | fixed |
| 154 | Notifications | Clicking one while the lead is busy loses the request | Read | fixed |
| 155 | Following up | Follow-ups to work from the phone or a group go to the main chat | Read | fixed |
| 156 | Voice | The first hold of the talk key before the microphone was allowed starts a recording that stays on | Read | fixed |
| 157 | Telegram | Messages from while the app was closed all run once online | Read | fixed |
| 158 | Tasks | Stopping a task during its first check doesn't stop it | Read | fixed |
| 159 | Reminders | An alarm that should ring until stopped ends after 2 minutes | Read | fixed |
| 160 | Reminders | "In 2 weeks" is read as minutes | Read | fixed |
| 161 | Tasks | A task for an agent that doesn't exist becomes a to-do without an error | Read | fixed |
| 162 | Watches | Removing a watch by its name does nothing | Read | fixed |
| 163 | Models | An answer from the on-device model still appears after Stop | Read | fixed |
| 164 | Watch and learn | Saving without a connection says "Learned" with the error as its text | Read | fixed |
| 165 | Memory | What memory failed to save once is never tried again | Read | fixed |
| 166 | Docs | Regular check-ins are on by default, the docs say off | Read | fixed |
| 167 | Settings | VoiceOver can't tell which choice is on: gender, effort, personality, appearance, Map or List, file filters | Seen | fixed |
| 168 | Settings | The switches and the menu under "Messages from other apps" have no name for VoiceOver | Seen | fixed |
| 169 | Settings | "Save" next to an empty key field looks ready but does nothing | Seen | not a fault: it is dimmed, and says what it needs |
| 170 | Settings | Choosing Gemini as the speech engine without a key does nothing and doesn't say why | Seen | not a fault: it is dimmed, and says what it needs |
| 171 | Groups | A folder named in a group doesn't open when clicked; in a chat it does | Seen | fixed |
| 172 | Docs | FEATURES.md still speaks of "Friday" and of pages that are gone | Seen | fixed |
| 173 | Hands | Two clicks on a covered window arrived as three: a click can be sent twice (in Chrome) | Seen | fixed |
| 174 | Groups by voice | "Empty the basket" does nothing, and the group can't be sent to a folder afterwards | Seen | fixed |
| 175 | Hands | The list of tabs can miss a window of the user's browser | Seen | fixed |
| 176 | Connectors | At the smallest window size with three tabs, the title breaks in two ("Connect / ors") | Seen | fixed |
| 177 | Groups | At the smallest window size, the hint in the message field runs out of its box, and the list beside the talk takes half the room | Seen | fixed |
| 178 | Rail | At the smallest window height, the last face is cut in half | Seen | fixed |
| 179 | Activity | Work for a widget shows its inner instructions ("no chat with the user; work quietly…") as its title | Seen | fixed |
| 180 | Widgets | A widget in trouble shows raw text ("Script exited 1: …") instead of what is missing | Seen | fixed |
| 181 | Widgets | A custom page taller than its tile is cut off at the top | Seen | fixed |
| 182 | Rail | Clicking an agent's face does nothing while another app is in front: the first click only brings the window forward | Seen | fixed |
| 183 | Messages from other apps | When a helper finishes or a wait ends for a talk on the phone, the answer stays in the app and isn't sent to the phone | Read | fixed |
| 184 | Widgets | A page that hides marks until they are ticked is put on white paper in dark mode | Seen | fixed |
| 185 | Widgets | A widget that needs a key says "Needs your Newsapi" | Seen | fixed |
| 186 | Canvas | The buttons at the top of the canvas have no name for VoiceOver | Seen | fixed |
| 187 | Widgets | One number on a "large" widget stands in a tall, empty tile, and a "large" list in a narrow one with its titles cut | Seen | fixed |
| 188 | Widgets | Agents give widgets colors of their own, jagged lines of 48 steps and long lines under the number | Seen | fixed |
| 189 | Widgets | A page an agent made leaves half of its tile empty | Seen | fixed |
| 190 | Widgets | A chart whose values hardly move is a flat block | Seen | fixed |
| 191 | Heartbeat | Only the lead agent looks at things on its own, once an hour; the others never do, and nobody has a list of what to watch | Seen | fixed |
| 192 | Loops | A repeating task goes on for ever: it can't be told what ends it | Seen | fixed |
| 193 | App | SquadDive doesn't open at login, and the Mac can sleep or slow it down while agents keep watch | Seen | fixed |
| 194 | Second look | A typed line break reads as a space, so correct work is called wrong and done over | Seen | fixed |
| 195 | Server mode | With `--serve`, scheduled tasks, reminders and the heartbeat never run | Seen | fixed |
| 196 | Window | When a briefing or a finished file comes in while you type on another page, the page changes and the rest of the sentence goes to another agent | Seen | fixed |
| 197 | Briefings | Somebody who sets SquadDive up in the evening gets an evening briefing in their first minute | Seen | fixed |
| 198 | Stability | A full disk while a log or memory is written, or another app closing its `--mcp` connection, crashes the app | Seen | fixed |
| 199 | Typing in the background | An agent that clicks inside existing text only gets the text box, not the place it clicked, so the next words land elsewhere | Seen | fixed |
| 200 | No model yet | Without a model, an agent asked about attached files answers with a total it made up. The same can happen when the connection drops | Seen | fixed |
| 201 | First run | Coming back to the setup by the Dock icon opens the window over it, with "Your assistant" in it and nobody there | Seen | fixed |
| 202 | Menus | The icon by the clock has 17 lines, most of them of no use while another app is in front, and the menu bar lacks them | Seen | fixed |
| 203 | Connectors | On the page of one service, Connectors in the rail and ⌘3 do nothing | Seen | fixed |
| 204 | Repeating | An agent that keeps pressing something dead is stopped too late: after 12 seconds its window loses the active look, and that counts as a change | Seen | fixed |
| 205 | Code | The strip with live windows from the old Board is still in the code, and nothing shows it | Read | removed |
| 206 | Stability | A test copy crashed once, inside SwiftUI, while macOS asked what is under the pointer | Seen once | open: not seen again, also not in 2.8 million such questions on every page with freed memory scrambled |
| 207 | Voice | Agents stop answering to their names after the microphone was switched or unplugged for a moment, until SquadDive is started again | User | fixed: every start listens with a new connection to the microphone |
| 208 | Command bar | After an agent looked something up by itself and had nothing to say, the bar shows what only the agent reads ("<follow_up>…", "[SILENT]") | User | fixed |
| 209 | Live | A request spoken in two breaths shows the note for the agent under the user's words | User | fixed, also in chats from before |
| 210 | Chat | A job done without a word says "1 step" | User | fixed: it says "Done", and the steps stay under "How I did it" |
| 211 | Live | "We leave on the 12th. Maya, find flights. Luna, check prices.": the opening sentence kept the rest from being divided, and Maya got it all | Filming | fixed: a sentence before the first name goes to everyone named after it |
| 212 | Browser | Typing into a field that already says something put the words in the middle of it, scrambled where the page swaps the field on a click | Filming | fixed: the field settles first, then the new words take the place of the old |
| 213 | Agents | A teammate's "done" (or a word from you) that arrived while a search was still to run ended the run with "API 400", and the thread stayed broken | Filming | fixed: it waits for the turn after, and a search given up halfway is taken out of the thread |
| 200 | Live | "You have control, work goes on when you pause" stays on the voice bar while agents in their own windows work on beside you | Seen | fixed |
| 201 | Steps | Steps on a web page read like code: `fill ] input(text) "From" value=""` | Seen | fixed |

## Wanted: widgets that can be anything

- Any agent can make a widget for whatever is asked and put it on the Board, in a chat of its own or in a group.
- If it needs an API or an MCP server, the agent does the wiring itself.
- If it needs a sign-in or a key from the user, the widget shows a button for exactly that. The same button shows in the chat.
- Once connected, the widget fills itself without the user asking again.

## What was tested, and how

- Widgets, real agents and a real model, in a copy (2026-12-27): 11 requests to two agents. Worked: earthquakes, Pomodoro, disk space,
  React docs through an MCP server the agent added itself, Bitcoin, habit list. Did not reach real data: Linear, Alpha Vantage, mail,
  NewsAPI, GitHub (issues 2 to 9).
- Every button, menu line and switch on every page of the window, pressed one by one in copies of the app with made-up work in them
  (about 330 presses, light mode, nothing left the app). Left out on purpose: whatever makes macOS ask something, downloads, the
  microphone, sign-ins to ChatGPT, and the tunnel.
- The code behind every button, setting, shortcut, command and engine, read by four reviewers (2026-12-27). "Read" in the table means
  found that way and not yet seen on screen.
- The built-in checks: vault, gateway, personality, files, audit, Markdown, local API, away, teaching, briefings, connecting, groups, steps,
  four agents at once, proactive work, group chats with real models, memory, the agents' own browser, screen recording, second look, wake
  words, OpenAI models, long chats, routines. All passed but squad voice (2 of 21) and windows in Chrome (3 of 21).
- Every page photographed at its smallest, normal and widest size, light and dark.
- Not tested, because it needs a person: a real microphone in a room, real sign-ins, Telegram and iMessage, sleep and wake.

## Tested again after fixing

- 552 unit tests in 70 suites pass, and the repo check finds nothing.
- Every item of the icon menu, the Dock icon's menu and the menu bar, chosen in light and dark. The download installs, updates and starts.
- The built-in checks on the finished app: stop, vault, gateway, audit, connecting, steps, second look, widgets, groups, four at once, proactive,
  wake words, squad voice, files, away, local API, teaching, routines, personality, capture, window keys, the agents' browser, canvas,
  slash commands and the desktop pieces. All pass. The canvas check failed three lines once while two copies ran at the same time, and
  passed alone twice.
- The buttons of the Board, Tasks, Memory, a group, Connectors, Runs, Files, a chat and two settings pages, pressed again. What did
  nothing was the choice already made, or a Save with an empty field. 64 of 64 clicks on the faces in the rail took.
- Real agents, 14 widget requests (weather, prices, rates, news, a timer, a bill splitter, the moon, a service to connect): all on the Board, in light and dark.
- Not run: working alongside an open Calculator, because the user had it open. Not tested, because it needs a person: a real
  microphone and speakers, real sign-ins, Telegram and iMessage, two displays, sleep and wake, a Gemini key, VoiceOver itself.
- Drops, with real agents and the app's own drag code: a file, a folder, an app window, a ⇧ group on a folder and on a window. The agents
  typed into the window with their own pointers, also when asked in a plain chat, with Live off. The user's pointer never moved.
- Heartbeat, with a real agent and a real file: put on the list, looked at by itself, silent while nothing changed, then noticed, done,
  told and taken off the list. A loop of every minute ended by itself after its two rounds.
- Opening at login is checked in the installed app only: copies made for tests may not do it.
- The whole way of a new user, with real clicks, keys and agents: first run, first question, a second agent, a widget from files, a group.
