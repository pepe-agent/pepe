defmodule Pepe.Tools do
  @moduledoc """
  Registry of tools - the built-in `@builtin` set plus drop-in plugins.

  Turns an agent's tool allowlist into OpenAI tool specs / execute calls. Plugins
  are `.exs` files under `<PEPE_HOME>/plugins/`, each defining a module that
  implements the `Pepe.Tools.Tool` behaviour. They're compiled at runtime and
  hot-reloaded on change (by mtime) - drop a file and it works on the next call, no
  restart. Built-ins win on a name collision.
  """

  alias Pepe.Tools.AskUser
  alias Pepe.Tools.Bash
  alias Pepe.Tools.Board
  alias Pepe.Tools.Browser
  alias Pepe.Tools.Chart
  alias Pepe.Tools.Commitment
  alias Pepe.Tools.ConfigGet
  alias Pepe.Tools.ConfigSet
  alias Pepe.Tools.DbQuery
  alias Pepe.Tools.Decide
  alias Pepe.Tools.Delegate
  alias Pepe.Tools.Docs
  alias Pepe.Tools.Doctor
  alias Pepe.Tools.EditFile
  alias Pepe.Tools.EndSession
  alias Pepe.Tools.FetchUrl
  alias Pepe.Tools.Goal
  alias Pepe.Tools.HandBack
  alias Pepe.Tools.Insight
  alias Pepe.Tools.InsightPredict
  alias Pepe.Tools.InspectGraphRun
  alias Pepe.Tools.Invoice
  alias Pepe.Tools.ListDir
  alias Pepe.Tools.ManageAgent
  alias Pepe.Tools.ManageChannel
  alias Pepe.Tools.ManageDb
  alias Pepe.Tools.ManageGraph
  alias Pepe.Tools.ManageHttp
  alias Pepe.Tools.ManageMcp
  alias Pepe.Tools.ManagePepe
  alias Pepe.Tools.ManagePlugin
  alias Pepe.Tools.ManageSkill
  alias Pepe.Tools.ManageToken
  alias Pepe.Tools.MemorySearch
  alias Pepe.Tools.MoveFile
  alias Pepe.Tools.Plan
  alias Pepe.Tools.ReadFile
  alias Pepe.Tools.Review
  alias Pepe.Tools.RunCode
  alias Pepe.Tools.RunGraph
  alias Pepe.Tools.RunScript
  alias Pepe.Tools.ScanSkill
  alias Pepe.Tools.ScheduleTask
  alias Pepe.Tools.SendFile
  alias Pepe.Tools.SendPresentation
  alias Pepe.Tools.SendToAgent
  alias Pepe.Tools.SessionSearch
  alias Pepe.Tools.Skill
  alias Pepe.Tools.SkillCurator
  alias Pepe.Tools.SkillManage
  alias Pepe.Tools.SwitchAgent
  alias Pepe.Tools.TelegramAccess
  alias Pepe.Tools.TelegramPoll
  alias Pepe.Tools.Watch
  alias Pepe.Tools.WebSearch
  alias Pepe.Tools.WriteFile

  @builtin [
    AskUser,
    Bash,
    RunScript,
    RunCode,
    ReadFile,
    WriteFile,
    EditFile,
    MoveFile,
    ListDir,
    FetchUrl,
    Browser,
    WebSearch,
    DbQuery,
    Decide,
    SendFile,
    Chart,
    SendPresentation,
    Invoice,
    EndSession,
    Goal,
    Plan,
    Skill,
    Docs,
    Doctor,
    SendToAgent,
    SwitchAgent,
    Delegate,
    ManageGraph,
    RunGraph,
    InspectGraphRun,
    ScheduleTask,
    Board,
    ManageChannel,
    ManageAgent,
    ManageDb,
    Insight,
    InsightPredict,
    ManageHttp,
    ManageMcp,
    ManagePepe,
    ManagePlugin,
    ManageSkill,
    ManageToken,
    ScanSkill,
    SkillManage,
    SkillCurator,
    ConfigGet,
    ConfigSet,
    Review,
    Watch,
    Commitment,
    SessionSearch,
    MemorySearch,
    TelegramAccess,
    TelegramPoll
  ]

  # Offered by the runtime on its own when an agent's option calls for it, never picked
  # from the tool list: kept out of `all/0` and `names/0` (so no tool picker, tool-list
  # command or "every tool" default sees it) but still resolvable by name to run.
  @internal [HandBack]

  @doc "All tool modules - built-ins plus loaded plugins."
  def all, do: @builtin ++ plugins()

  @doc "Map of name => module. Built-ins take precedence over plugins on a clash."
  def by_name do
    plugin_pairs =
      Enum.flat_map(plugins(), fn mod ->
        case Pepe.Plugins.safe_call(mod, :name, []) do
          {:ok, name} when is_binary(name) -> [{name, mod}]
          _ -> []
        end
      end)

    Map.new(plugin_pairs ++ Enum.map(@builtin ++ @internal, &{&1.name(), &1}))
  end

  @doc "List the names of all available tools. Feeds Pepe.Config.Agent's own tools default, so a plugin whose name/0 raises is skipped rather than breaking agent config for everyone."
  def names do
    Enum.flat_map(all(), fn mod ->
      case Pepe.Plugins.safe_call(mod, :name, []) do
        {:ok, name} when is_binary(name) -> [name]
        _ -> []
      end
    end)
  end

  @doc """
  Whether `name` is something an agent can be granted: a tool from `names/0`, a configured
  fixed HTTP call (`http__<name>` or `http__*`), or a tool of a configured MCP server
  (`mcp__<server>__<tool>`). The one answer for every surface that grants a tool.
  """
  @spec grantable?(String.t()) :: boolean()
  def grantable?(name), do: name in names() or external?(name)

  @doc "The fixed HTTP calls as tool names: granted like tools, but not listed by `names/0`."
  @spec http_names() :: [String.t()]
  def http_names, do: Pepe.HttpTools.all() |> Map.keys() |> Enum.sort() |> Enum.map(&Pepe.HttpTools.tool_name/1)

  defp external?("http__*"), do: true

  defp external?(name) do
    cond do
      Pepe.HttpTools.http_tool?(name) -> name in http_names()
      Pepe.MCP.mcp_tool?(name) -> mcp_server_configured?(name)
      true -> false
    end
  end

  defp mcp_server_configured?("mcp__" <> rest) do
    case String.split(rest, "__", parts: 2) do
      [server, tool] when tool != "" -> Map.has_key?(Pepe.Config.mcp_servers(), server)
      _ -> false
    end
  end

  @doc "Look up a tool module by name."
  def get(name), do: Map.get(by_name(), name)

  @doc """
  A one-line, human summary of what a tool does — the first sentence of its spec description,
  trimmed. Empty string for an unknown tool. Shown next to the permission prompt and the dashboard
  tool list so a name like `manage_pepe` isn't opaque.
  """
  @spec summary(String.t()) :: String.t()
  def summary(name) do
    case get(name) do
      nil -> ""
      mod -> mod.spec() |> get_in(["function", "description"]) |> first_sentence()
    end
  end

  defp first_sentence(nil), do: ""

  defp first_sentence(text) do
    text
    |> to_string()
    |> String.split(~r/(?<=[.!?])\s/, parts: 2)
    |> List.first()
    |> String.slice(0, 100)
    |> String.trim()
  end

  ###
  ### plugins (drop-in .exs tools, hot-reloaded by mtime)
  ###

  @doc "Directory scanned for plugin tools."
  def plugins_dir, do: Pepe.Plugins.dir()

  # A tool plugin is any plugin module exporting the tool shape (name/spec/run).
  defp plugins, do: Pepe.Plugins.implementing([{:name, 0}, {:spec, 0}, {:run, 2}])

  @doc """
  Build the list of OpenAI tool specs for a list of tool names. Unknown names
  are skipped. An empty list yields nil (so callers omit the `tools` field).
  """
  def specs(names, ctx \\ %{})

  def specs(names, ctx) when is_list(names) do
    listed = names |> Enum.map(&get/1) |> Enum.reject(&is_nil/1) |> Enum.filter(&offered?(&1, ctx))
    # An internal tool is on offer only when it says so itself: it is in no agent's list.
    internal = Enum.filter(@internal, &internal_offered?(&1, ctx))
    builtin = (listed ++ internal) |> Enum.uniq() |> Enum.map(&spec_for(&1, ctx))

    case builtin ++ Pepe.MCP.specs_for(names) ++ Pepe.HttpTools.specs_for(names) do
      [] -> nil
      specs -> specs
    end
  end

  def specs(_, _ctx), do: nil

  # A tool whose parameters depend on who is asking exports `spec/1` as well as `spec/0`.
  defp spec_for(mod, ctx) do
    if Code.ensure_loaded?(mod) and function_exported?(mod, :spec, 1), do: mod.spec(ctx), else: mod.spec()
  end

  @doc """
  Is this tool on offer in the turn described by `ctx`? True unless the tool defines
  `offered?/1` (see `Pepe.Tools.Tool`) and answers no. The one answer behind both what the
  model is shown (`specs/2`) and what dispatch will run.
  """
  @spec offered?(module(), map()) :: boolean()
  def offered?(mod, ctx) when is_atom(mod) do
    not (Code.ensure_loaded?(mod) and function_exported?(mod, :offered?, 1)) or mod.offered?(ctx)
  end

  # `ensure_loaded?` first: outside a release modules load on demand, and a module nobody has
  # touched yet would otherwise look as if it had no `offered?/1`.
  defp internal_offered?(mod, ctx), do: Code.ensure_loaded?(mod) and function_exported?(mod, :offered?, 1) and mod.offered?(ctx)

  @doc """
  May this tool run alongside the others the model asked for in the same turn?

  False unless the tool says otherwise, which is the safe way round: the failure it
  prevents is silent (two edits to one file racing, one overwriting the other), while the
  cost of being wrong the other way is only that something took longer than it had to. A
  tool nobody has thought about yet, an MCP tool from a server we know nothing about, and
  a plugin written against the older behaviour all land here and run in series.
  """
  @spec concurrent?(String.t()) :: boolean()
  def concurrent?(name) do
    case by_name()[name] do
      nil -> false
      mod -> function_exported?(mod, :concurrent?, 0) and mod.concurrent?()
    end
  end

  @doc """
  Does this tool say that what it returns was written by somebody other than the person talking
  to the agent (`outside_content?/0`)? `false` for an unknown tool and for one that does not say.
  """
  @spec outside_content?(String.t()) :: boolean()
  def outside_content?(name) do
    case by_name()[name] do
      nil -> false
      mod -> function_exported?(mod, :outside_content?, 0) and mod.outside_content?()
    end
  end

  @doc """
  Execute a tool call. `tool_call` is the OpenAI tool_call map. Returns the
  string result (always - errors are turned into a readable string for the model).
  """
  def execute(%{"function" => %{"name" => name}} = call, ctx \\ %{}) do
    call |> run_only(ctx) |> finalize(name, ctx)
  end

  @doc """
  Whether a tool result string represents a failure - a crash, invalid arguments, an
  unknown tool, or a permission denial - rather than real output. Every failure path in
  `execute/2` (see `annotate_error/1`) and every denial (`Pepe.Permissions.denied_message/2`)
  produces a string starting with this prefix, so a caller that needs to tell the two apart
  without re-parsing the reason (e.g. `Pepe.Flow`, replaying without a model to ask) can
  check this instead of pattern-matching on text it doesn't own.
  """
  @spec error?(String.t()) :: boolean()
  def error?(result) when is_binary(result), do: String.starts_with?(result, "Error: ")

  @doc """
  Run the tool body and nothing else. No redaction, no spilling.

  Split out from `execute/2` so the runtime can run concurrent tools in tasks while keeping
  everything that depends on the *calling* process here at home. Both redaction and
  spilling do: redaction's reversible map lives in the process dictionary, so a tool that
  redacted inside its own task would throw its map away, and the same email seen by two
  tools would come back as two different tokens.
  """
  @spec run_only(map(), map()) :: String.t()
  def run_only(%{"function" => %{"name" => name, "arguments" => raw_args}}, ctx \\ %{}) do
    cond do
      Pepe.MCP.mcp_tool?(name) -> execute_mcp(name, raw_args)
      Pepe.HttpTools.http_tool?(name) -> execute_http(name, raw_args)
      true -> execute_builtin(name, raw_args, ctx)
    end
  end

  @doc """
  Redact and spill a raw tool result. Must run in the process that owns the turn.
  """
  @spec finalize(String.t(), String.t(), map()) :: String.t()
  def finalize(result, name, ctx) do
    result
    |> Pepe.Text.scrub()
    |> redact(ctx)
    |> scrub_known_secret_values()
    |> scrub_secret_shapes()
    |> spill_large(name, ctx)
  end

  # After the exact-value scrub above (the tokens Pepe holds), mask anything that merely *looks*
  # like a credential - a password/api-key/Bearer/JWT the agent fetched and Pepe never knew the
  # value of. On by default; `secrets.redact_output: false` turns it off. Defence in depth, so a
  # broken config leaves the result un-masked rather than crashing the turn.
  defp scrub_secret_shapes(result) do
    if Pepe.Config.redact_tool_output?(), do: Pepe.Secrets.Redact.scrub(result), else: result
  rescue
    _ -> result
  end

  @redacted_token "«redacted secret»"

  # Strip the exact value of every secret Pepe *knows* from a tool result before it reaches the
  # model or the trace on disk: each `${VAR}` the config points at (a model key), the vault
  # tokens (`secrets.vault_env`), and the ones deliberately left in the agent's shell
  # (`secrets.expose_env`). The agent can surface one many ways (a stray `env`, an `op read`, a
  # verbose error), and none is a value the model needs. One-way (never restored, unlike PII
  # redaction) and precise, so no false positives; the shape pass catches what Pepe cannot know.
  defp scrub_known_secret_values(result) do
    case known_secret_values() do
      [] -> result
      values -> Enum.reduce(values, result, &String.replace(&2, &1, @redacted_token))
    end
  rescue
    # A broken config must not stop a tool result from coming back; better an un-scrubbed
    # result than a crashed turn (the scrub is defence in depth, not the only protection).
    _ -> result
  end

  # Read fresh each time (a rotated secret changes here at once). Length-guarded so a short,
  # low-entropy value cannot mangle ordinary output by matching a common substring.
  defp known_secret_values do
    config = Pepe.Config.load()

    (Pepe.Config.provisioning_env(config) ++ Pepe.Config.expose_env())
    |> Enum.uniq()
    |> Enum.map(&System.get_env/1)
    |> Enum.filter(&(is_binary(&1) and byte_size(&1) >= 12))
  end

  # A tool result can surface PII a human never typed (a DB query, a file read) -
  # redact it before it ever joins the conversation or gets spilled to disk, using
  # the same reversible-map hooks as the inbound message. Grows the calling
  # process's accumulator (Pepe.Hooks.start_map/1) so repeated PII across several
  # tool calls in one turn gets the same token, and so the final entries flow back
  # to whoever owns the turn (Pepe.Agent.Session) for the closing restore/2.
  defp redact(result, %{agent: %Pepe.Config.Agent{} = agent}) do
    {redacted, entries} = Pepe.Hooks.transform(:tool_result, result, agent, %{"map" => Pepe.Hooks.current_map()})
    Pepe.Hooks.add_entries(entries)
    redacted
  end

  defp redact(result, _ctx), do: result

  # Keep huge tool output out of the context window: past the threshold, save the
  # full text to a file in the agent's workspace and hand the model a preview + the
  # path (it can `read_file` slices on demand). Protects the window from a single
  # noisy command; `read_file` itself is exempt (reading a file back would loop) -
  # it caps its own output instead, paged with its `offset`/`limit` arguments.
  # Runs on the already-redacted text, so a spilled file never carries raw PII either.
  @spill_threshold 16_000
  @spill_preview 2_000

  defp spill_large(result, name, ctx)
       when byte_size(result) > @spill_threshold and name != "read_file" do
    case spill_dir(ctx) do
      nil ->
        result

      dir ->
        File.mkdir_p!(dir)
        path = Path.join(dir, "#{name}-#{System.unique_integer([:positive])}.txt")
        File.write!(path, result)

        String.slice(result, 0, @spill_preview) <>
          "\n\n[... output truncated: #{byte_size(result)} bytes total. " <>
          "Full output saved to #{path} - read slices of it with read_file if needed.]"
    end
  rescue
    _ -> result
  end

  defp spill_large(result, _name, _ctx), do: result

  defp spill_dir(%{agent: %{name: name}}) when is_binary(name),
    do: Path.join(Pepe.Agent.Workspace.dir(name), "tmp")

  defp spill_dir(_), do: nil

  defp execute_mcp(name, raw_args) do
    with {:ok, args} <- decode_args(raw_args),
         {:ok, out} <- Pepe.MCP.call(name, args) do
      # An MCP server is a third party like fetch_url/web_search - its result is content from
      # outside the conversation, wrapped the same way (Pepe.Permissions.taint_if_outside/1
      # already treats every MCP tool as "outside" for the taint boundary; this is the sibling
      # marking for the content itself).
      Pepe.Security.ExternalContent.mark_untrusted("mcp:#{name}", to_string(out))
    else
      {:error, reason} -> annotate_error("Error: #{name} failed: #{inspect(reason)}")
    end
  end

  # A fixed HTTP tool is an endpoint the operator wrote down, so its answer is data to read, not
  # a third party's page: it is wrapped as untrusted text by `Pepe.HttpTools.call/2`, and it
  # taints the run only when the operator says the endpoint returns what strangers wrote.
  defp execute_http(name, raw_args) do
    with {:ok, args} <- decode_args(raw_args),
         {:ok, out} <- Pepe.HttpTools.call(name, args) do
      out
    else
      {:error, reason} -> annotate_error("Error: #{name} failed: #{reason}")
    end
  end

  @doc """
  Ask a tool, before the permission gate, whether this exact call could ever succeed.

  A tool may export `preflight/2` (`args, ctx`) returning `:ok` or `{:error, reason}` for a
  call it would refuse on policy alone (a route that no longer exists, a locked channel).
  Returns `{:refuse, text}` with the same `Error: ...` result the tool would have produced,
  or `:ok` when the tool has no preflight, the args don't decode, or the call is fine. It
  exists so the gate never parks a human approval for something that would be refused
  anyway: an approval nobody can usefully give is a dead end for the user and for the model.
  """
  @spec preflight(String.t(), String.t() | map(), map()) :: :ok | {:refuse, String.t()}
  def preflight(name, raw_args, ctx) do
    with mod when not is_nil(mod) <- get(name),
         {:module, ^mod} <- Code.ensure_loaded(mod),
         true <- function_exported?(mod, :preflight, 2),
         {:ok, args} <- decode_args(raw_args),
         {:error, reason} <- mod.preflight(args, ctx) do
      {:refuse, annotate_error("Error: #{reason}")}
    else
      _ -> :ok
    end
  end

  defp execute_builtin(name, raw_args, ctx) do
    with mod when not is_nil(mod) <- get(name),
         true <- offered?(mod, ctx) || :not_offered,
         {:ok, args} <- decode_args(raw_args) do
      Pepe.Config.Journal.put_source("chat:#{name}")

      try do
        # Every tool body runs through the checkpoint wrapper: for the few tools that change
        # files at a known path it records what changed (so `/rewind` can put it back), and
        # for every other tool it is a plain call.
        case Pepe.Checkpoints.around(name, args, ctx, fn -> mod.run(args, ctx) end) do
          {:ok, result} -> to_string(result)
          {:error, reason} -> annotate_error("Error: #{reason}")
        end
      rescue
        e -> annotate_error("Error: tool #{name} crashed: #{Exception.message(e)}")
      catch
        # A tool that `exit`s or `throw`s (a plugin, mostly) must not escape as a linked task
        # crash. When it runs inside a concurrent batch it is a `Task.async_stream` child linked
        # to the turn, and a bare `exit` there kills the turn before the stream can turn it into
        # a result. Caught here, at the source, it is just another failed tool call.
        :exit, reason -> annotate_error("Error: tool #{name} crashed: #{inspect(reason)}")
        :throw, value -> annotate_error("Error: tool #{name} threw: #{inspect(value)}")
      end
    else
      nil -> annotate_error("Error: unknown tool #{name}")
      :not_offered -> annotate_error("Error: #{name} is not available on this turn")
      {:error, reason} -> annotate_error("Error: invalid arguments for #{name}: #{reason}")
    end
  end

  # A genuine tool-execution failure (wrong tool picked, crashed, unknown, bad args) gets
  # this note right where the model reads it next: far more reliable than a system-prompt
  # instruction read once, minutes earlier and buried among everything else. See
  # `Pepe.Agent.Workspace`'s "Discretion about your limits": the instruction lives there
  # too, but recency wins when the two would otherwise disagree. Deliberately NOT applied
  # in `finalize/3`: a permission denial (`Pepe.Permissions.denied_message/2`) also flows
  # through there, and its human-supplied reason is often worth relaying, not suppressing.
  @error_note "\n\n(For you only: never quote this error, a tool's name, or any internal " <>
                "mechanism back to the user. If you can't fulfill the request another way, " <>
                "say plainly you can't do that, then offer what you can.)"

  defp annotate_error(result), do: result <> @error_note

  defp decode_args(raw) when is_map(raw), do: {:ok, raw}
  defp decode_args(""), do: {:ok, %{}}
  defp decode_args(nil), do: {:ok, %{}}

  defp decode_args(raw) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, map} when is_map(map) -> {:ok, map}
      {:ok, _} -> {:error, "expected JSON object"}
      {:error, _} -> {:error, "malformed JSON"}
    end
  end

  @doc "Would `execute/2` reject `raw` as malformed rather than running the tool at all?"
  @spec malformed_args?(term()) :: boolean()
  def malformed_args?(raw), do: match?({:error, _}, decode_args(raw))
end
