# WhatsApp, Instagram and Messenger channels (example plugin)

Puts a Pepe agent on your Instagram professional account and your Facebook Page: direct messages and comments, and on your WhatsApp number. One package, three channels: `whatsapp`, `instagram` and `messenger`.

## Install

```bash
pepe plugin install @jhonathas/meta
```

## WhatsApp

WhatsApp used to be built into Pepe. Existing connections work again as soon as this plugin is installed, with the same settings and Callback URL. A new one:

```bash
pepe gateway whatsapp add support --agent helpdesk --phone-number-id 123456789012345 \
  --access-token '${WA_TOKEN}' --app-secret '${WA_APP_SECRET}' --verify-token my-verify-string
```

The full guide is at https://pepe-agent.com/en/docs/whatsapp/. The sections below are about Instagram and Messenger only: handoff, quiet hours and directives do not apply to WhatsApp.

## Set up in Meta

1. Create an app at developers.facebook.com and add Instagram (with Instagram Login) and, for the Page, Messenger.
2. In Pepe, under Integrations, create one connection per channel, bound to an agent, in Support mode. Fill in the access token, the app secret and a verify token of your choice.
3. In the app's Webhooks settings, set the callback URL to `https://YOUR_HOST/webhooks/<project>/instagram/<slug>` (or `.../messenger/<slug>`) with the same verify token.
4. Subscribe the fields. Instagram: `messages`, `message_echoes`, `comments`. Page: `messages`, `message_echoes`, `feed`. Subscribe the account or Page to the app too.
5. Publish the app (Live mode).

Permissions. Instagram: `instagram_business_basic`, `instagram_business_manage_messages`, `instagram_business_manage_comments`. Page: `pages_messaging`, `pages_manage_metadata`, `pages_read_engagement`, `pages_show_list`, `pages_read_user_content`, `pages_manage_engagement`.

For accounts you own or manage, Meta's overview says Standard Access is enough, while its webhook page asks Advanced Access for Instagram comment notifications. Test comments on your app before counting on them. Accounts of other people need App Review and business verification.

If Instagram deliveries are refused as unsigned, try the Instagram app secret from the dashboard instead of the app's own secret.

A Meta app has one callback URL for Instagram and one for Pages, so each connection needs its own app.

## Settings

| Setting | Use |
|---|---|
| Comments | `off` (default), `public` answers under the comment, `private` answers in a direct message |
| Quiet hours after a person | How long the agent stays quiet with a customer a person answered or took over (default 12) |

## What the agent can do

It ends its reply with a directive that the customer never sees.

| Directive | What happens |
|---|---|
| `[[META_HANDOFF]]` with `message`, `reason` | Sends the message, records the reason in the Pepe log and stays quiet with that customer |
| `[[META_PRIVATE]]` with `message` | On a comment, also sends the message privately. Meta allows one per comment |
| `[[META_SKIP]]` | Says nothing, for spam or a bare emoji |

Paste something like this into the agent's instructions:

````markdown
You answer on Instagram and Facebook. Keep replies short. Write your reply first, directives at the end.
A message starting with "Public comment by" is visible to everyone: never put prices of a specific
customer, orders or personal data there. Use [[META_PRIVATE]] for those.
Answer spam or a bare emoji with only [[META_SKIP]].
When the customer needs a person, end with:

```text
[[META_HANDOFF]]
message: I'm calling someone on our team.
reason: one line saying why
```
````

## How a person takes over

Answer from the Instagram or Page inbox and the agent stays quiet with that customer for the configured hours. This needs `message_echoes` subscribed. Another tool sending on the same account counts as a person. A handoff does not notify anyone by itself: the conversation is in the inbox, and the reason is in the Pepe log.

## Limits

- Meta only lets you answer someone who wrote first, within 24 hours of their last message. A comment allows one private message, within 7 days.
- Only new top level comments are answered, not replies inside a thread.
- Messages are cut at 1000 bytes.
- Pictures, audio, video and documents that customers send reach the agent. The agent cannot send files yet.
