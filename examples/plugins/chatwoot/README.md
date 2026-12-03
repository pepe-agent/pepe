# Chatwoot channel (example plugin)

Puts a Pepe agent behind a [Chatwoot](https://www.chatwoot.com) inbox, on every channel that inbox owns.

The agent answers only conversations Chatwoot marks `pending`. When a person takes over (`open`) it goes quiet, and it resumes when the conversation is back to `pending`.

## Install

```bash
pepe plugin install @jhonathas/chatwoot
```

## Set up

1. In Chatwoot, create an AgentBot and set its webhook URL to `https://YOUR_HOST/webhooks/<project>/chatwoot/<slug>`. Connect the bot to the inbox.
2. In Pepe, create the Chatwoot connection under Integrations and fill in the Chatwoot URL, account ID, API access token and webhook secret (the AgentBot's secret).

The webhook secret is required. Pepe checks the signature Chatwoot puts on every delivery and refuses anything unsigned, wrongly signed or older than five minutes, so keep both servers' clocks in sync. A Chatwoot version that does not sign AgentBot webhooks cannot be used. Only a development instance accepts unsigned requests.
