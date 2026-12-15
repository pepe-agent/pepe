---
title: HTTP calls
description: Let an agent call one address you chose, such as a webhook, without it ever seeing the address or the key.
---

Sometimes an agent has to trigger something that lives behind a key you do not want it to hold:
a webhook in your automation tool, an internal API, a form endpoint. Giving it a shell or the
key itself is the wrong answer, especially for an agent that talks to the public.

An **HTTP call** is the right-sized one. You write the address, the method and the key once.
The agent sees a tool with a name, a description and the few fields you allow, and nothing
else. It cannot change the address, cannot add a field you did not declare, and never reads
the key.

## Create one

From the terminal:

```bash
mix pepe http add send_pin \
  --url https://automation.example.com/webhook/send-pin \
  --description "Send a one-time code to the e-mail registered on an account." \
  --header "Authorization: Bearer ${AUTOMATION_TOKEN}" \
  --param "email:string:required:Registered e-mail"
```

Or open **HTTP calls** in the dashboard, or ask an agent that has `manage_http` to set it up in
a conversation. The three do the same thing and check the same rules.

- `--method` is `POST` by default. With `GET` the fields go in the query string, with the other
  methods they go in a JSON body.
- A `--param` is `name:type[:required][:description]`. Types are `string`, `integer`, `number`
  and `boolean`. Repeat the option for each field.
- Write the key as `${ENV_VAR}` so it stays out of `config.json`. A key pasted in plain is saved
  and flagged, like it is for an MCP server.
- `--timeout MS` changes the wait (15 seconds by default, 60 at most).

## Give it to an agent

An agent reaches a call as `http__<name>`: `http__send_pin` is one call, `http__*` is all of
them. Add it to the agent's tools. Every call goes through the permission gate, so an agent that
has to run on its own, with nobody there to approve, also lists it in `auto_approve`.

In a conversation, an agent that manages the other one does both: "give `support` the
`send_pin` call and let it run without asking" (`manage_agent` `add_tool`, then
`allow_unattended`). On the dashboard, tick the call under **Agents**, in Tools and in
Auto-approve. To grant it from the terminal:

```bash
mix pepe agent tools support --add http__send_pin
```

## Sign in once, use it in many calls

A **credential** is a way of signing in that you set up once, under a name, and pick on each call.
Pepe builds the header, so there is no base64 to do by hand.

| Type | You give | What is sent |
| --- | --- | --- |
| `basic` | username and password | `Authorization: Basic …` |
| `bearer` | token | `Authorization: Bearer …` |
| `header` | header name and value | that header, such as `X-API-Key` |

```bash
mix pepe http credential add automation --type basic \
  --username "exec:op read 'op://Vault/automation/username'" \
  --password "exec:op read 'op://Vault/automation/password'"

mix pepe http add send_pin --url https://automation.example.com/webhook/send-pin \
  --description "Send a one-time code." --credential automation
```

In the dashboard it is **+ New credential** on the **HTTP calls** page. In a conversation, ask an
agent that has `manage_http`: "create an automation credential with the username and password in my
vault and use it on the send_pin call". Change the credential and every call that uses it follows.

To change a call that already exists, use `update` (in a conversation: "switch send_pin to the automation
credential and remove its old Authorization header"; on the command line `mix pepe http update send_pin --credential automation
--remove-header Authorization`). It changes only what you name and keeps the address, the description
and the parameters as they were. The one exception is `--param`: giving it replaces the
whole set of parameters, so list all of them.

## A key kept in a vault

A header can point at your vault instead of an environment variable, so the key never has to be
copied to the server:

```bash
--header "Authorization: exec:op read 'op://Vault/item/field'"
```

`exec:` runs a command that prints the secret (1Password, HashiCorp Vault, a cloud CLI) and
`file:` reads it from a file. The reference is the whole header value, so what it returns must be
the full header, such as `Basic abc...`. The command only sees the variables you name in
`secrets.vault_env`, for 1Password `OP_SERVICE_ACCOUNT_TOKEN`. Ask an agent to add it
(`config_set secrets.vault_env`) or write it in `config.json`. If the value cannot be resolved,
the call is not made.

## What keeps it safe

- The address and the key live in the configuration and never reach the model.
- Only the fields you declared are accepted, with the type you declared. An extra field, a
  missing required one or the wrong type is refused before anything is sent.
- Redirects are not followed, so a server cannot send the call somewhere else.
- The address is trusted because you wrote it, so it can be an internal one.
- What comes back is marked as outside text. If the answer can carry what strangers wrote (a
  customer's message, a ticket), turn on `untrusted`: the agent then asks before using its other
  pre-approved tools.
- An answer longer than 20,000 characters is cut. A status other than 2xx is returned as it is,
  because "wrong code" often arrives as a 4xx and the agent has to read it.

## Example: check who is asking before answering

A support agent should tell a customer how their ads are doing, but only to the owner of the
account. The check belongs in your automation, not in the agent's good judgment:

1. `http__send_pin(email)`: the automation looks the account up and e-mails a code to the
   address on file. It answers the same way whether the account exists or not.
2. The customer reads the code and tells the agent.
3. `http__account_status(email, code)`: the automation checks the code, and only then returns the
   few fields the agent may share.

Make the last step check the code itself. If the lookup answered without it, an agent that was
talked into calling it directly would get the data anyway.
