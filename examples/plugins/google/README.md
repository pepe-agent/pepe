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
| `gmail_claim` | Take a temporary lease on an email so two runs do not work on it at once |
| `google_connect` | Connect a Google account from a conversation: a link to approve, then the token is saved |

## Letting an agent use them safely

Each action is a separate tool so you can grant them one by one. Reading mail or the calendar brings in text somebody else wrote, so from then on that run asks before using a pre-approved tool. An agent that has to act alone on incoming mail needs `trust_untrusted_content`; leave `gmail_spam` and `gmail_trash` out of its `auto_approve` and those two still wait for a person.

A reply that says "not interested" or "remove me" is not spam. Keep it out of `gmail_spam`: put it on your block list (a label such as `opt-out` works) and close politely.

`gmail_claim` keeps two runs from working on the same email: `claim` before starting returns a lease, and `done` (adds the `pepe-processed` label) or `release` need that lease. A lease lasts 15 minutes, so a run has to finish within that time: afterwards another run may claim the email, even if the first one is still working.

It is a lease, not a guarantee of doing something only once. A run that stops after sending but before `done` leaves the email free to be claimed again, so whatever acts on it should be safe to repeat, or check what was already sent first. `gmail_reply` does that check on its own and refuses to answer an email that already has a reply.

## Several mailboxes

The settings under Configure are the default account. Add named ones and choose which agents use each (needs a Pepe with named plugin accounts):

```bash
pepe plugin account google set sales --refresh-token '${GOOGLE_REFRESH_SALES}'
pepe plugin account google allow sales seller
pepe plugin account google deny default seller
```

`${GOOGLE_REFRESH_SALES}` is a reference: set that variable, with the token from the consent flow, in the environment Pepe runs in. 

An agent nobody gave anything uses the default account only. A named account needs its own refresh token (run the consent flow signed in to that mailbox) and shares the OAuth client. With several accounts, the tools take an `account`; use the same one a message id came from. `gmail_claim` leases are kept per account.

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
project, enable the Calendar and Gmail APIs, and fill in the client ID and secret. The
refresh token you do **not** have to mint by hand: give an agent `google_connect` and ask it
to "connect my Gmail". It sends you a Google link, you sign in and choose **Allow**, and your
browser ends on a page that does not load (`http://localhost...`). That is expected: copy the
whole address from the browser bar and send it back in the chat. Pepe trades it for the token
and saves it; the token is never shown. While the OAuth app is External and in "Testing", add your
Google account under **Test users** (OAuth consent screen, Audience), or Google refuses the
approval with `access_denied`. Doing it by hand needs these scopes:

- `https://www.googleapis.com/auth/calendar`
- `https://www.googleapis.com/auth/gmail.modify`

While the OAuth app is external and its publishing status is "Testing", Google expires the refresh token after 7 days. For unattended use, publish the app (or make it internal to your Workspace). If the token has expired, run the consent flow again and replace it.

`google_connect` asks for the same two scopes. For a named mailbox, run it with that `account`
(an agent that was given the mailbox), signed in to that mailbox on Google's page.
