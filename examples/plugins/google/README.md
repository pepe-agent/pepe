# Google Workspace tools (example plugin)

Calendar and Gmail as agent **tools**, shipped as a drop-in plugin. It implements
the `Pepe.Tools.Tool` behaviour, so `Pepe.Tools.all/0` discovers it with no core
change; grant an agent any of the tool names and it can use them.

## Tools

| Tool | What it does |
|------|--------------|
| `gcal_upcoming` | List upcoming events on the primary Google Calendar |
| `gcal_create_event` | Create an event (summary, start, end, description) |
| `gmail_search` | Search Gmail: message id, thread id, date, unread flag, sender and subject |
| `gmail_read` | Read the full body of a message or of its whole conversation |
| `gmail_send` | Send a new plain-text email |
| `gmail_reply` | Reply in the same conversation, refusing to answer the same email twice |
| `gmail_organize` | Mark read or unread, archive, add or remove your labels |
| `gmail_spam` | Move to spam (only as `malicious` or `unrelated_advertising`) or take back out |
| `gmail_trash` | Move to trash or restore; there is no permanent delete |
| `gmail_claim` | Claim an email before working on it, so it is handled once |

## Letting an agent use them safely

Each action is a separate tool so you can grant them one by one. Reading mail or the calendar brings in text somebody else wrote, so from then on that run asks before using a pre-approved tool. An agent that has to act alone on incoming mail needs `trust_untrusted_content`; leave `gmail_spam` and `gmail_trash` out of its `auto_approve` and those two still wait for a person.

A reply that says "not interested" or "remove me" is not spam. Keep it out of `gmail_spam`: put it on your block list (a label such as `opt-out` works) and close politely.

`gmail_claim` keeps one email from being handled twice: `claim` before working on it, `done` when finished (adds the `pepe-processed` label), `release` to give it up. A claim left behind by a run that died expires after 15 minutes. `gmail_reply` refuses on its own to answer an email that already has a reply.

## Install

```bash
pepe plugin install @jhonathas/google-workspace
```

Then give an agent the tools it should have:

```bash
mix pepe agent add assistant --tools gcal_upcoming,gcal_create_event,gmail_search,gmail_read,gmail_send,gmail_reply,gmail_organize,gmail_spam,gmail_trash,gmail_claim
```

## Auth (OAuth2)

Fill in the client ID, client secret and refresh token under Plugins, Configure, or let the plugin read them from the
environment at call time, so nothing sensitive lands in `config.json`:

```bash
export GOOGLE_CLIENT_ID=...apps.googleusercontent.com
export GOOGLE_CLIENT_SECRET=...
export GOOGLE_REFRESH_TOKEN=...
```

The plugin mints a fresh access token on each call, so there is none to paste or renew.

To get these: create an OAuth client (type "Desktop app") in a Google Cloud
project, enable the Calendar and Gmail APIs, and run the consent flow once for
the scopes you need:

- `https://www.googleapis.com/auth/calendar`
- `https://www.googleapis.com/auth/gmail.modify`

The consent step returns the refresh token you export above. (A future
`mix pepe oauth login google` can automate this by reusing `Pepe.OAuth`, which
already does the Authorization-Code + PKCE loopback flow.)
