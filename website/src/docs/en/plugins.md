---
title: Plugins
description: Extend Pepe with your own tools and channels by installing plugins with their own settings.
---

A plugin is a file you install to teach Pepe something new, with no rebuild and no
restart: drop it in and it works. Most plugins do one of two things: add a **tool**
the model can call, or add a **channel provider** (a new webhook-based messaging
platform). This page covers those two shapes in depth, the most common by far, plus
shorter looks at the rest below.

A plugin can also take other shapes: a **persistent-connection channel** (one that
needs a long-lived websocket, not just a webhook, see [Slots](/en/docs/slots/)), an
**HTTP route of its own** (an OAuth callback, a custom endpoint, see below), a
**realtime audio provider** (duplex voice, see below), a **model protocol adapter**,
a **hook** (rewrites conversation content for real, chained and inline, see below),
a **policy** (vetoes a tool call, or a whole run, before it happens; a check that
couldn't run counts as a refusal, so it fails closed), or a **run observer** (watches
the loop from outside, read-only, the one shape that can't affect anything). A plugin
can also occupy a [**slot**](/en/docs/slots/): memory search, web search, the sandbox a
shell command runs in, conversation compaction, or the entire reasoning loop.

Under the hood, every plugin is Elixir compiled at runtime from `~/.pepe/plugins/`,
and a module is matched against whichever shape(s) it implements.

## The Tool behaviour

```elixir
@callback name() :: String.t()
@callback spec() :: map()
@callback run(args :: map(), ctx :: map()) ::
            {:ok, String.t()} | {:error, String.t()}
```

| Callback | Purpose |
|---|---|
| `name/0` | The function name the model calls, e.g. `"read_file"`. Must be unique across all tools; a plugin never wins a name collision with a built-in. |
| `spec/0` | The OpenAI-style function spec: name, plain-language description, and a JSON Schema for the parameters. This is what the model reads to decide when and how to call the tool. |
| `run/2` | Runs the call. `args` is the decoded arguments (a string-keyed map); `ctx` carries the current run's context (below). Return `{:ok, text}` or `{:error, message}`; either way it's turned into a string and fed back to the model, so write it for the model to read. |

`Pepe.Tools.Tool.function/3` builds the spec envelope for you, so you only
supply the name, description, and parameters.

A complete, working tool, saved as an `.exs` and installed (see below):

```elixir
defmodule MyPlugin.Reverse do
  @behaviour Pepe.Tools.Tool

  import Pepe.Tools.Tool, only: [function: 3]

  @impl true
  def name, do: "reverse_text"

  @impl true
  def spec do
    function("reverse_text", "Reverse the characters in a piece of text.", %{
      "type" => "object",
      "properties" => %{
        "text" => %{"type" => "string", "description" => "The text to reverse."}
      },
      "required" => ["text"]
    })
  end

  @impl true
  def run(%{"text" => text}, _ctx) do
    {:ok, String.reverse(text)}
  end

  def run(_args, _ctx), do: {:error, "missing 'text'"}
end
```

The second `run/2` clause is good practice: if the model omits a required
argument, return a clear error instead of crashing (a crash is caught too, but
a tailored message helps the model recover on the next turn).

**`ctx`**, the second argument to `run/2`, carries the current run: `ctx[:agent]`
(the running agent, e.g. `%{name: "assistant"}`), `ctx[:session_key]` (the live
conversation, absent for one-shot runs), `ctx[:cwd]` (the working directory).
Treat every key as optional. Tools that read/write files resolve paths through
`Pepe.Agent.Workspace`; tools that call an outside API usually ignore `ctx`
entirely and just reach for the bundled `Req` HTTP client, no extra dependency
needed.

**A tool that returns text somebody else wrote.** A plugin that reads a ticket tracker, a
wiki or a mailbox returns text its sender chose, which the model then reads next to the
user's own words. Declare it with an optional `outside_content?/0`:

```elixir
@impl true
def outside_content?, do: true
```

Once a run has taken in such a result, `auto_approve` stops applying to it for the rest of
that run, exactly as after `fetch_url`: a tool that would have run unasked asks, and the person
sees the command first. Also frame the text itself with
`Pepe.Security.ExternalContent.mark_untrusted/2` so the model reads it as quoted material. A
tool that says nothing is treated as before.

## The Channel provider behaviour

A channel provider teaches Pepe to speak a new messaging platform over the
existing generic inbound webhook: no new route, just a new module in the
registry.

```elixir
@callback name() :: String.t()
@callback verify(config :: map(), params :: map()) :: {:ok, String.t()} | :error
@callback authenticate(config :: map(), raw_body :: binary(), headers :: map()) :: :ok | :error
@callback parse(payload :: map()) :: {:ok, [inbound]} | :ignore
@callback deliver(config :: map(), to :: String.t(), text :: String.t()) :: :ok | {:error, term()}
```

| Callback | Required? | Purpose |
|---|---|---|
| `name/0` | yes | Registry key and the `:provider` segment of the webhook URL, e.g. `"whatsapp"`. |
| `verify/2` | yes | Answers the platform's handshake `GET` when you register the webhook URL. `{:ok, challenge}` or `:error` if the provider has none. |
| `authenticate/3` | yes | Checks an inbound `POST`'s signature against the connection's secret. `:ok` to accept, `:error` to drop it. |
| `parse/1` | yes | Normalizes a decoded payload into zero or more `%{from, text, id}` messages, or `:ignore` for things with nothing to act on (receipts, status updates). |
| `deliver/3` | yes | Sends a text reply to `to` (a provider address: phone number, channel id, ...). |
| `label/0` | no | Human label for the dashboard (defaults to `name/0`). |
| `config_schema/0` | no | Fields the dashboard renders to configure a connection, same shape as a plugin manifest's `config` array (below). |
| `respond/3` | no | A **synchronous** HTTP reply to the raw `POST`, for protocols that need one before any agent work (Slack's URL-verification challenge, Discord's `PING`). `{:reply, status, content_type, body}` or `:cont` to fall through to `parse/1`. |
| `deliver_file/4` | no | Sends a file as an attachment. Omit it and `send_file` just reports the channel can't receive files. |
| `addressed?/2` | no | Does this payload address the bot, so it should get a reply? Lets a provider tell a mention or DM from other channel talk (default when omitted: always addressed). Whether a channel answers without a mention is its `/mention` setting, applied by Pepe, not by the provider. |
| `deliver_blocks/3` | no | Renders structured content (see [Presentation blocks](#presentation-blocks) below) into the platform's own native UI. Omit it and the `send_presentation` tool still delivers, flattened to plain text through `deliver/3` instead. |

### Presentation blocks

A tool can send richer content than plain text (a table, a row of buttons) via the
`send_presentation` tool and the shared `Pepe.Presentation` block schema:

```
%{"type" => "text", "text" => "..."}
%{"type" => "table", "headers" => [...], "rows" => [[...], ...]}
%{"type" => "buttons", "buttons" => [%{"label" => "...", "value" => "..."}]}
```

Slack renders these as real Block Kit today (a `section` per text/table block, an
`actions` block of real buttons). A provider that hasn't added `deliver_blocks/3` yet
still gets the content: `Pepe.Presentation.to_text/1` flattens it to readable plain text,
sent through the provider's ordinary `deliver/3`. So a tool that sends blocks works on
every channel immediately, richly only where a provider has bothered to render them.

## The PluginRoute behaviour - a plugin's own HTTP route

`Pepe.Webhooks.Provider`'s inbound event contract is fixed - one shape, for chat
platforms. `Pepe.PluginRoute` is for anything that needs its own: an OAuth redirect
callback that must land on Pepe's own public domain, a custom REST/RPC endpoint.

```elixir
@callback route_prefix() :: String.t()
@callback call(conn :: Plug.Conn.t(), path :: [String.t()]) :: Plug.Conn.t()
```

`call/2` gets the raw `Plug.Conn` (already past the endpoint's own body-parsing) and
the path segments after your own prefix - full control, the same as any hand-written
Plug, since Pepe can't anticipate every shape a plugin's own protocol needs. A crashing
`call/2` answers `500`, never takes the request process (or anything else) down with it.

**Building one, step by step:**

1. Write a module implementing `route_prefix/0` and `call/2`:

   ```elixir
   defmodule MyPlugin.OAuthCallback do
     @behaviour Pepe.PluginRoute

     @impl true
     def route_prefix, do: "weather_oauth"

     @impl true
     def call(conn, _path) do
       # handle the provider's redirect, exchange the code, etc.
       Plug.Conn.send_resp(conn, 200, "connected")
     end
   end
   ```

2. Save it as `~/.pepe/plugins/weather_oauth.exs` and install it:
   `pepe plugin install ~/.pepe/plugins/weather_oauth.exs`.
3. **Enable the route explicitly** - claiming a prefix in code exposes nothing on its
   own, a **second, deliberate** opt-in is required, because a route (unlike a tool)
   answers any inbound request, not one the agent's own model decided to make:

   ```bash
   pepe plugin route list                 # every installed route-claiming plugin, enabled or not
   pepe plugin route enable weather_oauth # now reachable at /plugin-routes/weather_oauth/...
   pepe plugin route disable weather_oauth
   ```

4. Point whatever needs to reach it (an OAuth app's redirect URL, a webhook sender) at
   `https://your-domain/plugin-routes/weather_oauth/...` - the path segments after the
   prefix arrive in `call/2`'s second argument.

## The Realtime provider behaviour - duplex audio

None of Pepe's other extension points hold a continuous, two-way stream - a tool call,
a webhook, a slot occupant are all request/response or one-shot. `Pepe.Realtime.Provider`
is that primitive: a plugin owns everything about how inbound audio becomes an outbound
reply (a hosted realtime model, a streaming-STT-then-TTS pipeline), and a new WebSocket
channel carries the bytes.

```elixir
@callback name() :: String.t()
@callback start(agent :: map(), opts :: keyword(), sink :: pid()) :: {:ok, session :: term()} | {:error, term()}
@callback push_audio(session :: term(), chunk :: binary()) :: :ok | {:error, term()}
@callback push_text(session :: term(), text :: String.t()) :: :ok | {:error, term()}   # optional
@callback stop(session :: term()) :: :ok
```

A client joins `realtime:<agent_name>` (`realtime:default` for the default agent) with
`{"provider": "your_provider_name"}` in the join payload, then pushes binary chunks on
the `"audio"` event. `start/3`'s `sink` is the pid to send events back to for as long as
the session lives: `{:realtime_audio, chunk}`, `{:realtime_text, text}`, or
`{:realtime_stopped, reason}` if the provider ends the session on its own. Additive, not
a slot - several providers can be installed, and a client picks one by name per
connection; nothing needs enabling globally the way a `Pepe.PluginRoute` does. Pepe ships
no realtime provider itself - this is the extension point a plugin fills in.

**Building one, step by step:**

1. Write a module implementing `name/0`, `start/3`, `push_audio/2`, `stop/1`, and
   optionally `push_text/2`. The example below is an echo provider - it sends back
   whatever audio it receives, plus a caption for each chunk. Good enough to develop
   a client against before a real STT/TTS or hosted-model backend exists:

   ```elixir
   defmodule EchoRealtime do
     @behaviour Pepe.Realtime.Provider

     @impl true
     def name, do: "echo_realtime"

     @impl true
     def start(agent, _opts, sink) do
       send(sink, {:realtime_text, "session started for #{agent.name}"})
       {:ok, sink}
     end

     @impl true
     def push_audio(sink, chunk) do
       send(sink, {:realtime_text, "echoing #{byte_size(chunk)} bytes"})
       send(sink, {:realtime_audio, chunk})
       :ok
     end

     @impl true
     def push_text(sink, text) do
       send(sink, {:realtime_text, "echo: " <> text})
       :ok
     end

     @impl true
     def stop(_sink), do: :ok
   end
   ```

   `start/3`'s own `sink` argument doubles as the session term here, since this
   provider has no real connection/process of its own to track - a provider talking to
   an actual upstream (a hosted model, a local STT/TTS pipeline) would return something
   that identifies *that*, and use `sink` only for sending events back.

2. Save it as `~/.pepe/plugins/echo_realtime.exs` and install it:
   `pepe plugin install ~/.pepe/plugins/echo_realtime.exs`. Nothing else to enable - a
   realtime provider has no slot to pin and no route to turn on; it's live the moment
   it's installed, waiting for a client to ask for it by name.
3. From a client, join `realtime:<agent_name>` on the existing WebSocket
   (`/socket/websocket`) naming it in the payload:

   ```js
   let ws = new WebSocket("ws://localhost:4000/socket/websocket");
   ws.onmessage = (e) => console.log(JSON.parse(e.data));
   ws.onopen = () => {
     ws.send(JSON.stringify({
       topic: "realtime:default", event: "phx_join",
       payload: { provider: "echo_realtime" }, ref: 1
     }));
   };
   ```

4. Push binary chunks on the `"audio"` event once joined; `{:realtime_audio, ...}`/
   `{:realtime_text, ...}` events come back the same way any other channel push does.

## The Hook behaviour - real content mutation

A hook actually rewrites conversation content, inline, on the same synchronous path
`pii_redact`/`llm_redact`/`http_redact`/`presidio` already run on. This is how a
context-compaction or content-redaction plugin does real work - not to be confused with
a run observer (below), which can only watch.

```elixir
@callback name() :: String.t()
@callback stages() :: [:inbound | :outbound | :learn | :tool_result]
@callback run(stage, text :: String.t(), settings :: map(), ctx :: map()) ::
            {:ok, String.t()} | {:ok, String.t(), [%{"fake" => String.t(), "real" => String.t()}]}
```

`:inbound` runs on the user's text before the model sees it; `:outbound` on the reply
before it's sent back; `:tool_result` on a tool's raw output before it joins the
conversation. An agent opts into hooks by name (`mix pepe agent add NAME --hooks
your_hook,pii_redact`) - a plugin hook is additive alongside the four built-ins, and a
built-in always wins a name clash, so pick a name distinct from `pii_redact`/`llm_redact`/
`http_redact`/`presidio`.

Hooks chain: with `--hooks bracket,exclaim`, `exclaim` sees `bracket`'s already-mutated
text, in order - sequential, each one seeing the previous one's output, not a fan-out.
Return the (possibly unchanged) text, and optionally a list of reversible-map entries
(`fake` a token, `real` the value it replaced) if you want them restored on the way back out.

**Fail-open, on purpose**: a hook that raises falls back to the input text rather than
breaking the turn. A hook mutates or redacts - it never blocks. To veto a call outright,
see `Pepe.Permissions.Policy` below, a deliberately different, narrower mechanism.

## The Policy behaviour - vetoing a tool call

A policy plugin can refuse a tool call before it runs, for a reason only your plugin
knows (a company rule, an external allowlist service, a rate limiter).

```elixir
@callback name() :: String.t()
@callback check(tool_name :: String.t(), args :: map(), ctx :: map()) ::
            :allow | :ask | {:ask, String.t()} | :deny | {:deny, String.t()}
```

Every installed policy is consulted on **every** gate call, for every agent it applies
to - not opt-in like a hook, since installing one only ever adds restriction. It's
checked before Pepe's own pre-approval logic, so a policy can veto even a call the
operator already marked `:always`-approved. Short of an outright refusal,
`:ask`/`{:ask, reason}` forces a human to look at a call that would otherwise have been
silently pre-approved - the reason shows up alongside the prompt. Most restrictive wins
across every installed policy: `:deny` beats `:ask` beats `:allow`.

"Applies to" can still be narrowed - by the operator, never by the agent itself, which
would defeat the point:

```bash
pepe policy list                                      # every installed policy + its scope
pepe policy scope no_bash_policy --agents support --projects acme
pepe policy scope no_bash_policy --clear              # back to applying everywhere
```

or directly in `config.json` (`"policy_scope"`, by policy name). No entry for a policy's
name means unscoped - every agent, the default and the original behavior. An agent can
never opt itself out; only whoever configures the scope decides where a given policy is
even consulted.

**Fail-closed - the one deliberate exception in this whole plugin system.** Every other
plugin surface in Pepe degrades to "as if it weren't installed" on a crash or timeout.
A policy plugin is the opposite: a `check/3` that raises, hangs past its timeout, or
returns anything other than an explicit `:allow` **denies the call**. A security check
that couldn't run is not the same thing as one that passed.

```elixir
defmodule MyPlugin.NoBashPolicy do
  @behaviour Pepe.Permissions.Policy

  @impl true
  def name, do: "no_bash_policy"

  @impl true
  def check("bash", _args, _ctx), do: {:deny, "bash is blocked on this instance"}
  def check(_name, _args, _ctx), do: :allow
end
```

Add an optional `check_run/3` to veto a whole run, before any tool call and before the
first model call - the only way to say "don't process this message at all" (a banned
sender, a message-level rate limit), since `check/3` never fires for a turn that never
calls a tool:

```elixir
@callback check_run(agent :: map(), first_message :: String.t(), ctx :: map()) ::
            :allow | :ask | {:ask, String.t()} | :deny | {:deny, String.t()}
```

## The RunObserver behaviour

A run observer watches an agent's turn from outside - useful for logging, metrics, or
alerting on what an agent does, without touching what it does. It is strictly
observation-only: it never sees the conversation's message history, can't block a turn,
and can't change anything about it, only find out what already happened, after the fact.

```elixir
@callback name() :: String.t()
@callback subscriptions() :: [atom()]
@callback handle_event(event :: atom(), payload :: term(), meta :: map()) :: any()
```

`subscriptions/0` names which event types you want - any of `:run_start`, `:tool_call`,
`:tool_denied`, `:tool_result`, `:assistant`, `:assistant_delta`, `:failover`,
`:output_cap`, `:usage`, `:inline`, `:done`, `:error`, `:run_end`. `handle_event/3` is
called once per event you subscribed to, in the order the turn produced them. `payload`
is the event tuple itself (e.g. `{:tool_result, "web_search", "..."}`) - with one
exception: `:tool_call` arrives as `{:tool_call, name}`, without its arguments, since
those haven't been through redaction yet and can carry secrets.

A minimal example that logs every tool call and the final answer:

```elixir
defmodule MyPlugin.ToolLogger do
  @behaviour Pepe.Agent.RunObserver
  require Logger

  @impl true
  def name, do: "tool_logger"

  @impl true
  def subscriptions, do: [:tool_call, :done]

  @impl true
  def handle_event(:tool_call, {:tool_call, name}, _meta), do: Logger.info("tool called: #{name}")
  def handle_event(:done, {:done, content}, _meta), do: Logger.info("run finished: #{String.slice(content, 0, 80)}")
end
```

Dispatch is asynchronous and isolated: a hung or crashing observer never slows down or
breaks the conversation it's watching. One that fails 3 times in a row is disabled -
across every future run, not just the one that tripped it - so a broken observer never
keeps paying its own detection cost forever, and never spams your logs with the same
failure. There's nothing to grant an agent for this one - installed is enabled.

## The registry

`Pepe.Tools.all/0` returns the built-in tools followed by every loaded plugin
tool; `Pepe.Webhooks` does the same for channel providers. Built-ins and
plugins are merged into a single registry, and the two shapes settle a name
collision in opposite ways. For tools, a built-in always wins, so pick a tool
name distinct from `read_file`, `web_search`, and the rest of `pepe tools`. For
channel providers, a plugin of the same name wins, which is how you replace a
bundled provider with your own version of it.

### Granting a tool to an agent

Installing a plugin does not hand its tools to every agent; only the tools
listed on an agent are exposed to it, gated the same as a built-in.

**CLI:** `pepe agent add assistant --tools reverse_text,web_search,read_file`

**Dashboard:** open the agent under Agents and tick the tool; plugin tools
appear alongside built-ins.

**By chat:** an agent with `manage_agent` can turn on a tool for itself:

> You: enable the reverse_text tool
>
> Agent: enabled reverse_text; you can use it from your next message

To grant a tool to a *different* agent, `manage_agent`'s `add_tool` action does
it (scoped to the agents the caller is allowed to manage, confirms with you
first):

> You: give the support agent the gmail_search tool
>
> Agent: I will add gmail_search to the "support" agent. Confirm?

## Where plugins live and how they load

Plugins live under `~/.pepe/plugins/` (follows `PEPE_HOME`). Pepe scans that
folder recursively for `.exs` files, compiles each once, and recompiles a file
only when it changes on disk. Drop a file in, it works with no restart; edit it,
the change lands on the next tool call. One file can define several modules
(the Google example below ships ten tools that way).

A plugin is one of two shapes: a bare `.exs` file, or a **package** (a
directory with a `manifest.json` and one or more `.exs` files).

Runtime compilation carries one honest limit: **a plugin cannot bring a new
external dependency with it.** Elixir resolves and compiles dependencies at
build time, so a plugin can only use the libraries Pepe already ships (`Req`,
`Jason`, the standard library, and the rest of its deps). A plugin that needs a
brand-new library is not a drop-in; it would mean rebuilding Pepe. In practice
this is rarely a constraint, since a tool that calls an HTTP API and a channel
provider like Chatwoot need nothing beyond what is already bundled, which is
why they install cleanly.

## Installing a plugin

The source is a local file, a local directory, a `.tar.gz`, a URL to any of
those, or a [PepeHub](https://hub.pepe-agent.com) reference, and `install` unrolls whatever
you give it into the plugins directory. A GitHub repo URL is fetched as its
source archive and extracted, taking the default branch (`main`, then
`master`) when no branch is given; add `/tree/<branch>` to the URL to take a
different one. A `.tar.gz`, local or remote, is extracted and the package
placed under the `name` from its manifest. A directory is copied in as it is,
and a bare `.exs` file is copied straight across.

A PepeHub reference is either the short `@handle/name` form or the package's
own page URL copied straight from `hub.pepe-agent.com`: both resolve to the
same package, so either one works. Pointing `plugin install` at a name that
turns out to be a skill on PepeHub, not a plugin, fails with a clear message
telling you to use `skill install` instead.

**CLI:**

```bash
pepe plugin install ./my_plugin.exs
pepe plugin install https://github.com/you/pepe-myplugin
pepe plugin install @jhonathas/backup-tool
pepe plugin list
pepe plugin remove google
```

**Dashboard:** the Plugins page takes a GitHub URL, `.tar.gz` URL, or local
path; you tick a box confirming you trust the source, then Install. Installed
plugins list with a Remove button and, when the plugin declares settings, a
Configure button.

**From chat, with `manage_plugin`:** an agent holding this tool can install on
your behalf: `scan` a source first to see what it does, then `install`,
`list`, `remove`. It runs the same security scan as the CLI, but with no
`--force` escape hatch: a dangerous verdict is always refused from chat, and
the agent will tell you to review the code and run `--force` yourself at a
terminal if you still want it.

## Setting a plugin up from the terminal

A plugin declares its fields once and gets both the dashboard form and the commands, with no code of its own. A channel (the fields of `config_schema/0`) is set up per connection with `pepe gateway CHANNEL add|list|set-agent|remove`, which is how the built in WhatsApp channel works too. A plugin with settings of its own (the `config` of its manifest) uses `pepe plugin config NAME`.

```bash
pepe gateway chatwoot add naty --agent naty --base-url https://chat.example --account-id 1 \
  --api-token '${CHATWOOT_TOKEN}' --webhook-secret '${CHATWOOT_SECRET}'
pepe gateway chatwoot list
pepe gateway chatwoot help

pepe plugin config google --client-id '${GOOGLE_CLIENT_ID}'
pepe plugin config google
```

Each field becomes a flag, with underscores written as dashes. Give secrets as `${ENV_VAR}`, in single quotes. In `config_schema/0`, a field may add `"required" => true`, or a `"default"` in which `{slug}` and `{SLUG}` stand for the connection's name.

## The security scan

A plugin is ordinary Elixir with full access to the running app; installing
one is a trust decision, the same as installing any other software on your
machine. Install only from a source you trust, and prefer pinning a specific
version or commit.

Before it's placed on disk, `Pepe.Skills.Sentinel` scans the code. It reads
the **structure** of the code (its parse tree), not just the raw text, so it
flags dangerous calls precisely:

- shelling out (`System.cmd`, `:os.cmd`),
- dynamic eval (`Code.eval_string`),
- unsafe deserialization (`:erlang.binary_to_term`),
- destructive filesystem calls (`File.rm_rf`),
- atom exhaustion (`String.to_atom`),
- reading the environment or secret paths (`~/.ssh`, the Pepe config),
- network access.

Because it reads the structure rather than the words, it catches the aliased
and Erlang forms of those calls too, and it does not trip over the same words
when they appear in a comment or a string. It never executes the code, and
returns one of three verdicts:

- **clean**: no findings.
- **caution**: flagged but often legitimate (a channel plugin *should* make
  network calls); shown, doesn't block.
- **danger**: no good reason to be here; blocks the install.

```bash
pepe plugin scan ./my_plugin.exs        # scan without installing
pepe plugin install ./risky.exs --force # proceed anyway, after you've reviewed it
```

<div class="note"><strong>A plugin runs with full access.</strong> The scan is
a safety net, not a substitute for reading the code yourself.</div>

## The manifest and the Configure dialog

A package's `manifest.json` names it, describes it, and, most usefully,
declares the settings it needs. From the bundled Google example:

```json
{
  "name": "google",
  "version": "0.3.0",
  "description": "Google Workspace tools: read/create Calendar events and search, read, answer and organize Gmail, as agent tools.",
  "provides": ["tool:gcal_upcoming", "tool:gcal_create_event", "tool:gmail_search", "tool:gmail_read", "tool:gmail_send", "tool:gmail_reply", "tool:gmail_organize", "tool:gmail_spam", "tool:gmail_trash", "tool:gmail_claim", "tool:google_connect"],
  "files": ["google.exs"],
  "config": [
    {"key": "client_id", "label": "OAuth client ID", "type": "text", "hint": "...apps.googleusercontent.com"},
    {"key": "client_secret", "label": "OAuth client secret", "type": "secret"},
    {"key": "refresh_token", "label": "Refresh token", "type": "secret", "per_account": true, "hint": "minted once from the consent flow"}
  ]
}
```

Each `config` entry is one field: `key` (the name your code reads), `label`
(shown in the form), `type` (`"text"`, `"secret"` for a masked input, or
`"select"` with an `"options"` list), and an optional `hint`. The dashboard
reads this array and renders the Configure dialog; a new plugin needs no new
screen. A value can be a `${ENV_VAR}` reference, stored literally and resolved
from the environment only when read, so secrets never sit expanded in the
config file.

Read a saved setting from your plugin's code with `Pepe.Plugins.config/3`
(name is the package name from the manifest; the third argument is a default):

```elixir
secret = Pepe.Plugins.config("google", "client_secret")
region = Pepe.Plugins.config("myplugin", "region", "us-east-1")
```

A common pattern: prefer the dashboard value, fall back to an environment
variable, so the plugin works whether the operator fills the form or exports a
variable (the Google example below does exactly this).

A plugin can also save a value it worked out by itself, such as the token its
sign-in callback just received, with `Pepe.Plugins.put_config/2`. It merges into
what is already saved, and a `nil` removes a key:

```elixir
Pepe.Plugins.put_config("myplugin", %{"access_token" => token, "pending_state" => nil})
```

The Configure dialog only rewrites the fields the manifest declares, so a value
saved under a key of the plugin's own is still there after the operator saves
the form.

### Translating a plugin

A plugin written in English can speak Pepe's language to the operator. Add an
`"i18n"` block to the manifest, one entry per language, every part optional:

```json
"i18n": {
  "pt-BR": {
    "description": "Ferramentas da Acme.",
    "config": {"client_id": {"label": "ID do cliente", "hint": "Na aba Auth do app."}},
    "text": {"connected": "Conta conectada"}
  }
}
```

`description` and each field's `label` and `hint` then show in the dashboard in
the language Pepe is set to. `text` holds the plugin's own words, the ones a
person reads (the page a sign-in lands on, a message a channel sends), fetched
with the English as the default:

```elixir
Pepe.Plugins.text("myplugin", "connected", "Account connected")
```

Whatever is not translated shows in English: a missing language, a missing key
or an empty text is never an error. Portuguese from Portugal borrows from
Brazilian Portuguese before falling back to English. Leave what the model reads
(a tool's description, its error messages) in English; it costs fewer tokens and
the agent answers in the conversation's language anyway. `Pepe.Plugins.locale/0`
gives the language itself, for a plugin that wants to decide on its own.

## Several accounts for one plugin

One company, several mailboxes: sales, support, finance. A plugin that supports it keeps its Configure form as the **default** account and takes named ones next to it. The Google Workspace plugin (0.3.0) does.

```bash
pepe plugin account google set sales --refresh-token '${GOOGLE_REFRESH_SALES}'
pepe plugin account google set support --refresh-token '${GOOGLE_REFRESH_SUPPORT}'
pepe plugin account google allow sales seller      # seller: the default one and sales
pepe plugin account google deny default seller     # seller: only sales
pepe plugin account google list
```

`${GOOGLE_REFRESH_SALES}` is a reference: set that variable in the environment Pepe runs in.

On the dashboard, accounts are added in the plugin's Configure dialog and checked on each agent, under Access.

- An agent nobody gave anything uses the default account only, so nothing changes until you grant one.
- An agent with several accounts gets an `account` option on the plugin's tools. With one, it just uses it.
- What makes an account different (for Google, the refresh token) is never borrowed from the default one: an incomplete account fails instead of acting on the wrong mailbox. The rest, such as the OAuth client, is shared unless the account sets its own.
- `*` gives an agent every account, including ones added later.
- Pre-approving a tool (`auto_approve`) covers it on every account the agent has.
- An agent that manages others can pass on only accounts it may use itself (`manage_agent`, "google:sales").

For a plugin of your own, mark in the manifest the fields each account must have for itself, ask which account a call is about, and add the option to the tool's parameters:

```json
{"key": "refresh_token", "label": "Refresh token", "type": "secret", "per_account": true}
```

```elixir
def spec(ctx) do
  case Pepe.Plugins.account_parameter("myplugin", ctx) do
    nil -> spec()
    account -> put_in(spec(), ["function", "parameters", "properties", "account"], account)
  end
end

def run(args, ctx) do
  with {:ok, account} <- Pepe.Plugins.resolve_account("myplugin", args["account"], ctx) do
    token = Pepe.Plugins.account_config("myplugin", account, "refresh_token")
    # ...
  end
end
```

## Example: the Google Workspace tool plugin

`examples/plugins/google/google.exs` ships ten tools in one file:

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

Each action is a separate tool so you can grant them one by one. Reading mail or the calendar brings in text somebody else wrote, so from then on that run asks before using a pre-approved tool. An agent that has to act alone on incoming mail needs `trust_untrusted_content`; leave `gmail_spam` and `gmail_trash` out of its `auto_approve` and those two still wait for a person.

```bash
pepe plugin install ./examples/plugins/google
pepe agent add assistant --tools gcal_upcoming,gcal_create_event,gmail_search,gmail_read,gmail_send,gmail_reply,gmail_organize,gmail_spam,gmail_trash,gmail_claim
```

It authenticates with OAuth2, using a client ID, a client secret and a refresh
token resolved at call time; nothing sensitive baked into the code. The plugin
mints a fresh access token on each call, so there is none to paste or renew:

```bash
export GOOGLE_CLIENT_ID=...apps.googleusercontent.com
export GOOGLE_CLIENT_SECRET=...
export GOOGLE_REFRESH_TOKEN=...
```

Get the client ID and secret from an OAuth client (type "Desktop app") in a Google Cloud
project with the Calendar and Gmail APIs enabled. You do not have to mint the refresh token by
hand: give an agent `google_connect` and ask it to "connect my Gmail". It sends a Google link,
you sign in and choose **Allow**, and the browser ends on a page that does not load
(`http://localhost...`). That is expected: copy the whole address from the browser bar and send
it back in the chat. Pepe trades it for the token and saves it, and never shows it. While the OAuth app is External and in "Testing", add your Google account under **Test users** (OAuth consent screen, Audience), or Google refuses the approval with `access_denied`. Or fill the
same fields in the plugin's Configure dialog, storing secrets as `${ENV_VAR}` references.

One tool's full source, showing the pattern end to end:

```elixir
defmodule Pepe.Plugins.GCalUpcoming do
  @moduledoc "List the next few events on the primary Google Calendar."
  @behaviour Pepe.Tools.Tool

  import Pepe.Tools.Tool, only: [function: 3]
  alias Pepe.Plugins.Google.API

  @impl true
  def name, do: "gcal_upcoming"

  # Anybody can send an invite, so event titles are text a stranger wrote.
  @impl true
  def outside_content?, do: true

  @impl true
  def spec do
    function("gcal_upcoming", "List upcoming events on the user's primary Google Calendar.", %{
      "type" => "object",
      "properties" => %{
        "max" => %{"type" => "integer", "description" => "How many events to return (default 10)."}
      }
    })
  end

  @impl true
  def run(args, ctx) do
    max = args["max"] || 10
    now = DateTime.utc_now() |> DateTime.to_iso8601()

    API.with_token(args, ctx, fn token ->
      params = [maxResults: max, orderBy: "startTime", singleEvents: true, timeMin: now]

      case API.get("https://www.googleapis.com/calendar/v3/calendars/primary/events", token, params) do
        {:ok, %{"items" => [_ | _] = items}} -> {:ok, API.untrusted("calendar", format_events(items))}
        {:ok, _} -> {:ok, "No upcoming events."}
        error -> error
      end
    end)
  end

  defp format_events(items) do
    Enum.map_join(items, "\n", fn e ->
      start = get_in(e, ["start", "dateTime"]) || get_in(e, ["start", "date"]) || "?"
      "#{start}  #{e["summary"] || "(no title)"}"
    end)
  end
end
```

> You: what's on my calendar tomorrow, and email a summary to sam@example.com
>
> Agent: (calls gcal_upcoming, then gmail_send) You have 3 events tomorrow. I emailed the summary to sam@example.com.

## Example: the Chatwoot channel plugin

`examples/plugins/chatwoot/` shows the other shape: a **channel**, not a tool.
It registers a `chatwoot` provider so Pepe can sit behind a
[Chatwoot](https://www.chatwoot.com) inbox as the AI agent, across every
channel Chatwoot owns (WhatsApp, web widget, Instagram, ...).

```bash
pepe plugin install ./examples/plugins/chatwoot
```

**Native human handoff, no extra glue.** Chatwoot carries the handoff signal
in every webhook: the conversation `status`. The plugin implements `parse/1`
to answer only conversations marked `pending` (bot-owned); the moment a human
agent takes over (`open`), Pepe goes quiet, and resumes when it's back to
`pending`.

**The agent can act on the conversation.** It ends its reply with a directive that the channel carries out and the customer never sees: `[[CHATWOOT_HANDOFF]]` tells the customer once, leaves a private note, optionally assigns a team or person, opens the conversation and confirms it is open. `[[CHATWOOT_RESOLVE]]`, `[[CHATWOOT_NOTE]]`, `[[CHATWOOT_LABELS]]` and `[[CHATWOOT_PRIORITY]]` close it, annotate it, tag it and rank it. A directive has no conversation ID to get wrong and needs no tool permission.

```text
[[CHATWOOT_HANDOFF]]
message: I'm passing your case to a specialist.
reason: Asks about commission.
```

**What it reads.** An email with an empty body is read by its subject, auto-replies and `no-reply` senders are not answered, attachments reach the agent (which can send files back), and Chatwoot shows it typing while it works. The plugin's `README.md` has the full list of fields and the instructions to paste into the agent.

**Setup, in Chatwoot:** create an AgentBot, point its outgoing webhook at
`https://YOUR_HOST/webhooks/<project>/chatwoot/<slug>`. The connection holds
`base_url`, `account_id`, an `api_token` and a `webhook_secret` (the AgentBot's
secret), the last two as `${ENV_VAR}`, via `config_schema/0`, filled from the
dashboard under Integrations (the Plugins page links there). The secret is required: every delivery's signature is checked, and
unsigned, wrongly signed or stale requests are refused outside development.

> This is one of two mutually exclusive ways to run WhatsApp: **either**
> WhatsApp direct in Pepe (the built-in `whatsapp` provider) **or** WhatsApp on
> Chatwoot with Pepe behind it (this plugin). Never connect the same number to
> both.

## Example: the Instagram and Messenger channels

`examples/plugins/meta/` is one package with two channels, `instagram` and `messenger`, covering direct messages and comments. Install it with `pepe plugin install @jhonathas/meta` and create one connection per channel under Integrations.

Comments are off until you set them to `public` (answered under the comment) or `private` (answered in a direct message). The agent hands a customer to a person with `[[META_HANDOFF]]`, sends something privately from a comment with `[[META_PRIVATE]]` and ignores spam with `[[META_SKIP]]`. When a person answers from the Instagram or Page inbox, the agent stays quiet with that customer for 12 hours, or as long as you set.

Meta only allows answering someone who wrote first, within 24 hours, and one private message per comment. The plugin's `README.md` walks through the Meta app, the webhook fields and the permissions.

## Delivering a file, not just text

A tool's `run/2` only ever returns text. To hand the person in the
conversation an actual file (a spreadsheet, a PDF), don't reinvent delivery;
call the built-in `send_file` tool with a path; Pepe resolves the channel from
the session and delivers it there. Grant `send_file` to an agent and it just
works from chat, on any channel whose provider implements `deliver_file/4`.

## Checklist

**Writing a tool:**

1. Implement `name/0`, `spec/0`, `run/2`; give it a name distinct from every
   built-in.
2. Return `{:ok, text}` / `{:error, message}` from `run/2`, written for the
   model to read.
3. Need credentials or options? Ship a `manifest.json` with a `config` array,
   read them with `Pepe.Plugins.config/3`.

**Writing a channel:**

1. Implement `name/0`, `verify/2`, `authenticate/3`, `parse/1`, `deliver/3`;
   add `config_schema/0` if it needs dashboard-configured credentials.
2. Add `respond/3` only if the platform's protocol needs a synchronous reply
   before any agent work; `deliver_file/4` only if it can receive attachments.

**Either way:** scan it (`pepe plugin scan SRC` or `manage_plugin scan`),
install it, review what the scan found, then grant the tool to an agent (CLI,
dashboard, or `manage_agent` from chat); a channel needs no grant, it's live
the moment it's installed.
