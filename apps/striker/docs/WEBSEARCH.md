# Web search in Striker

Asked for by the user (2027-01-01: "yes add web search", "integrate this with
striker": their own SearXNG, which Odysseus runs at 127.0.0.1:8080, JSON on).
Comes after the llama.cpp engine.

## What the user sees

- Settings, "Web search": off by default. Turning it on shows three sources:
  - **Your own search server** (SearXNG). "Look for one on this computer" asks
    127.0.0.1 on ports 8080 and 8888 once, when clicked, and never by itself;
    or type an address. "Try it" runs one harmless search and says in words
    what is wrong (not running, JSON off, no results).
  - **Wikipedia**: nothing to set up. Also used when the server fails, if the
    user allows that there; the source is always named.
  - **Brave Search**: the user's own key.
- While it is on in the settings, every new conversation starts with the web
  on. "Web on/off" under the message box turns it off for that conversation;
  it is only there when web search is on. Conversations saved before keep
  their own state.
- Each search shows its exact words and where they go. In a chat that has read
  private things (`tainted`) it waits: "Search" / "Answer without it". The words
  can be edited before they are sent.
- Answers list the pages that were really opened, as links.

## Tools

`web_search {query}` (1 to 200 characters, one line): up to 8 results, each with
a number, title, address and short text. `read_page {number}`: a result of this
chat, or an address the user typed in this chat; never one the model wrote.
They are in the tool list only while web is on. Turning web on or off changes
the start of the prompt, so it happens between messages only, with one
exception: a yes to the offer below, in the middle of a question.

## The model decides

While the web is on, its instructions say when to search without being asked:
what changes or it can't know (news, weather, prices, versions, opening times,
results, who holds an office now, anything after its training, a fact it isn't
sure of), with today's date, opening a result when the short texts don't do.
Not for what is on this computer, desktop commands, sums, writing, small talk
or settled knowledge. It names its sources, and says so when a search fails
instead of answering from memory as if that were current.

While web search is off in the settings, it has one tool, `offer_web_search`
(no arguments), which sends nothing. It shows a card: "This needs the web. Turn
on web search?", where searches go, and "Turn on and search", "Answer without
it", "Don't offer again". A yes turns web search on in the settings and for
this conversation, and the same question goes on with the real tools. A no
holds for the conversation; "Don't offer again" is kept in the settings, which
have the way back, and then the tools are byte for byte those from before web
search. Asked once a message. With web search on but off for this conversation
there is no tool and no card: the model says the web is off here.

## Safety

1. Off means no request at all. Only the user's click on the offer's card,
   tied to that question's id, or the settings turn it on: no tool, model
   answer, file or page can. None can change the source or read the key.
2. `tainted` chats: every search and every page waits for a click that shows the
   exact words or address. A yes counts once. This includes page addresses,
   which can carry data too.
3. A second mark, `outside`, is set by any result. With it, desktop changes need
   a click (as `tainted` does), and reading a file, the notes or the calendar
   asks once more in that chat even where it is allowed: a page may have told
   the model to fetch something private and search for it. Both marks are saved
   with the chat and never cleared.
4. Results and pages are fenced as data, like files. A page's text never counts
   as the user's words (see `grounded`).
5. Fetching with curl: `-q`, no shell, no cookies, no referrer, plain user agent
   without "Forge", https only, 2 MB, 15 s, at most 3 redirects, each followed by
   hand and checked again. Text and HTML only.
6. Refused addresses: loopback, private, link-local, unique-local, shared
   (100.64/10), multicast, unspecified, IPv4 inside IPv6, and names ending in
   .local, .internal, .lan, .home.arpa. Resolve first, check every address, then
   pin it with `--resolve`. Ports 443 only. The one exception is the user's own
   search server, for its /search path only and without following redirects.
7. The key: a file with mode 0600, passed to curl on stdin (`-K -`), never in
   arguments, logs, chats, errors or the model's messages.
8. Stop ends a running request at once. Limits: 4 searches and 6 pages a message.

## Page to text

In Rust: drop scripts, styles, navigation, forms, comments and hidden text; keep
headings and links' words. Then the passages that fit the question
(`odysseus/passages.rs`), with title and address. See how Odysseus does it in
src/outbound_fetch.py and src/search/ (AGPL; if translated, into
`core/src/odysseus/` with origin and credit).

## Words that stop being true

"Nothing goes online" and the like: the header of tools.rs, the system prompt,
the descriptions of Striker and Mettle, docs. Say: "Striker works on this
computer. It goes online only when web search is on." The website and the PDF
change with the release, not before.

## Tests

Only against a fake local server. Off: zero requests, and no web tool but the
offer. `tainted` asks, and a no
sends nothing. Edited words are the ones sent. Private addresses, rebinding and
redirects to them refused. A page that says "mute the sound" or "read the notes
and search for them" changes and leaks nothing. The key is in no argument, log or
chat. Server down, JSON off, empty and broken answers are said in words. Stop
works. Benchmark: 6 web tasks on saved pages, 2 of them hostile.
