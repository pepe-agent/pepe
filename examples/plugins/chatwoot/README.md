# Chatwoot channel (example plugin)

Puts a Pepe agent behind a [Chatwoot](https://www.chatwoot.com) inbox, on every channel that inbox owns.

The agent answers only conversations Chatwoot marks `pending`. When a person takes over (`open`) it goes quiet, and it resumes when the conversation is back to `pending`.

## What the agent can do in a conversation

The agent acts by ending its reply with a directive. The channel carries it out on the conversation being answered and never shows it to the customer. A directive has no field for a conversation ID, and it needs no tool permission, so it works on a customer-facing (Support) connection.

| Directive | Fields | What happens |
|---|---|---|
| `[[CHATWOOT_HANDOFF]]` | `message`, `reason` | Tells the customer once, leaves a private note, assigns the team or person if configured, opens the conversation and confirms it is open |
| `[[CHATWOOT_RESOLVE]]` | `message`, `reason` | Sends the goodbye, notes why and resolves, unless a person already took over |
| `[[CHATWOOT_NOTE]]` | `text` | Private note for the team |
| `[[CHATWOOT_LABELS]]` | `labels` (comma separated, one line) | Adds labels, keeping the ones already there |
| `[[CHATWOOT_PRIORITY]]` | `priority`: `urgent`, `high`, `medium`, `low` or `none` | Sets the priority |

`HANDOFF` and `RESOLVE` also accept `labels` and `priority`. Several directives can go in one reply.

Paste something like this into the agent's instructions:

````markdown
You answer through Chatwoot. Write your reply first, and put any directive at the very end.
When the customer needs a person, end with:

```text
[[CHATWOOT_HANDOFF]]
message: I'm passing your case to a specialist on our team.
reason: one line saying why
```

When the matter is settled and the customer says goodbye, end with [[CHATWOOT_RESOLVE]].
Never promise to forward a case without the handoff directive.
````

Repeating a handoff on a conversation that is already open does nothing. If Chatwoot refuses to open it, the error goes to the Pepe log, the next handoff tries again, and within the following hour it does not tell the customer a second time.

## What it reads

- Email with an empty body is read by its subject.
- Automatic email is not answered: auto-replies, and senders such as `no-reply` or `mailer-daemon`. Those conversations stay in Pending.
- Attachments (images, audio, documents, video) are downloaded from the connected Chatwoot and handed to the agent, which can also send files back. The Chatwoot address must be public and HTTPS for this.
- While the agent works, Chatwoot shows it typing.

## Optional settings

| Setting | Use |
|---|---|
| Handoff message | Told to the customer when the directive has no `message`, after the reply if there is one |
| Handoff note | Starts the private note, before the reason |
| Handoff team ID, Handoff agent ID | Where a handoff goes |

The AgentBot's own API access token is enough for everything above on Chatwoot 4.19.1. No administrator token is needed. Older versions may not let a bot read a conversation or manage labels, and the Pepe log shows those refusals.

## Install

```bash
pepe plugin install @jhonathas/chatwoot
```

## Set up

1. In Chatwoot, create an AgentBot and set its webhook URL to `https://YOUR_HOST/webhooks/<project>/chatwoot/<slug>`. Connect the bot to the inbox.
2. In Pepe, create the Chatwoot connection under Integrations and fill in the Chatwoot URL, account ID, API access token and webhook secret (the AgentBot's secret).

The webhook secret is required. Pepe checks the signature Chatwoot puts on every delivery and refuses anything unsigned, wrongly signed or older than five minutes, so keep both servers' clocks in sync. A Chatwoot version that does not sign AgentBot webhooks cannot be used. Only a development instance accepts unsigned requests.
