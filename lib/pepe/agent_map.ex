defmodule Pepe.AgentMap do
  @moduledoc """
  How the agents are wired together, read from the config: where each one gets messages from,
  whom it can message or edit, what it is able to do, and which of those paths let somebody
  outside the team get to an agent with real power.

  Read-only. It describes what the configuration allows, not what any run actually did (that
  is `Pepe.Trace`), and it cannot see what an agent's instructions tell it to do.

  ## What counts as open to outside people

    * a webhook connection that is not in `admin` mode (a support channel, open to anyone),
      or an `admin` one with no list of who may write (workspace chats like Slack aside);
    * a Telegram bot with no allowlist and no approval requirement;
    * a widget API key, which lives in public page source.

  An admin-mode webhook with no `trainers` lets every sender use `/agent` too.

  A Telegram bot with no `trainers` list treats every sender as its operator: they may
  switch to any agent with `/agent` (unless switching is locked) and answer the permission
  question themselves.

  ## What counts as a path

  `can_message` is followed for risk when the agent holds `send_to_agent`, `switch_agent` or
  `board` (a card runs its assignee) and both ends are in the same project (what those tools
  enforce), or `run_graph`, whose steps run a peer with its own tools.
  `delegate` hands a peer's worker only the tools that need no approval, so it is drawn but
  not followed.
  """

  alias Pepe.Config
  alias Pepe.Project

  @powers [
    terminal: ~w(bash run_script run_code),
    database: ~w(db_query manage_db),
    settings:
      ~w(manage_pepe manage_agent manage_channel manage_token manage_mcp manage_http manage_plugin config_set manage_skill skill_manage telegram_access),
    files: ~w(write_file edit_file move_file)
  ]

  # Reaching one of these from outside is what the page warns about.
  @sensitive [:terminal, :database, :settings]

  @type power :: :terminal | :database | :settings | :files | :external

  # Chats whose members are already inside the team's own workspace.
  @workspace_chats ~w(slack msteams googlechat)

  # The order channels are listed in on a card.
  @entry_order [:telegram, :webhook, :widget, :api, :bound, :schedule, :watch]

  # How the tool list is read, most consequential first; anything else is `:other`.
  @categories [
    terminal: @powers[:terminal],
    database: @powers[:database],
    settings: @powers[:settings] ++ ~w(config_get scan_skill skill_curator telegram_poll),
    agents: ~w(send_to_agent switch_agent delegate manage_graph run_graph inspect_graph_run board),
    files: ~w(read_file write_file edit_file move_file list_dir send_file send_presentation export_invoice),
    web: ~w(fetch_url browser web_search)
  ]

  @doc "Tool names grouped by what they are for, empty groups left out."
  def categories(names) do
    known = Enum.flat_map(@categories, &elem(&1, 1))

    (Enum.map(@categories, fn {category, tools} -> {category, Enum.filter(names, &(&1 in tools))} end) ++
       [other: Enum.reject(names, &(&1 in known))])
    |> Enum.reject(fn {_, tools} -> tools == [] end)
  end

  @doc """
  The whole map: `%{agents: [...], links: [...], findings: [...], open_keys: n}`.

    * an agent is `%{name, description, model, tools, auto_approve, powers, unasked?,
      trusts?, entries, messages, manages, broken}`: `unasked?` when something sensitive it has runs
      without approval, `messages` and `manages` are the handles it may message
      and administer, `broken` the names on those lists that match no agent;
    * an entry is `%{kind, name, public?, operator?, switch?, anyone_approves?, count}` (a channel, API key,
      schedule, watch, or conversations bound to the agent);
    * a link is `%{from, to, kind}` where kind is `:message`, `:delegate`, `:unused`
      (allowed, but the agent has no tool to use it) or `:manage`;
    * a finding is `%{agent, entry, level, paths}`, one per agent open to outside people that
      can get to something sensitive. `level` is `:unasked` when something there would run
      with nobody on the team approving it, `:waits` when it would stop for approval. A path
      is `%{path: [handle], powers: [power], switch?}`, `switch?` meaning the person gets
      there themselves with `/agent`;
    * `open_keys` counts API keys not tied to one agent. With no key at all the API only
      answers the server's own machine (`PepeWeb.Plugs.ApiAuth`), so that is not a way in.
  """
  def build do
    agents = Config.agents()
    names = MapSet.new(agents, & &1.name)
    entries = entries(agents)

    nodes =
      Enum.map(agents, fn a ->
        %{
          name: a.name,
          description: a.description,
          model: a.model,
          tools: Enum.filter(a.tools, &is_binary/1),
          auto_approve: List.wrap(a.auto_approve),
          powers: powers(a.tools),
          unasked?: unasked?(a),
          trusts?: a.trust_untrusted_content == true,
          entries: Map.get(entries, a.name, []),
          messages: for(ref <- a.can_message, to = resolve(ref, names), to != nil, do: to),
          manages: for(other <- agents, other.name != a.name, Config.can_manage?(a, other.name), do: other.name),
          broken: for(ref <- a.can_message ++ List.wrap(a.can_manage), ref != "*", resolve(ref, names) == nil, uniq: true, do: ref)
        }
      end)

    links = Enum.flat_map(agents, &(message_links(&1, names) ++ manage_links(&1, agents)))

    %{
      agents: Enum.sort_by(nodes, & &1.name),
      links: links,
      findings: findings(nodes, links),
      open_keys: Enum.count(Config.api_tokens(), &(&1["agent"] in [nil, ""]))
    }
  end

  @doc "Every `{agent open to outside people, sensitive agent it leads to}` pair, for before/after."
  def exposures do
    for f <- build().findings, p <- f.paths, into: MapSet.new(), do: {f.agent, List.last(p.path)}
  end

  @doc """
  A note for whoever just changed an agent, when the change opened a way from outside that was
  not there `before` (from `exposures/0`); `nil` when it opened none.
  """
  def warning(before) do
    case exposures() |> MapSet.difference(before) |> Enum.sort() do
      [] ->
        nil

      opened ->
        paths =
          Enum.map_join(opened, "; ", fn
            {same, same} ->
              "people outside can now talk to #{same}, which has a terminal, database or settings access"

            {open, reached} ->
              "people outside who talk to #{open} can now reach #{reached}, which has a terminal, database or settings access"
          end)

        "WARNING, tell the person this plainly: #{paths}. Offer to undo it. The Agent map page in the dashboard shows the path."
    end
  end

  @doc "The kinds of power a tool list adds up to."
  def powers(tools) do
    tools = List.wrap(tools)
    known = for {power, names} <- @powers, Enum.any?(tools, &(&1 in names)), do: power
    # MCP and plugin tools can be anything, so they show up rather than pass for harmless.
    if Enum.any?(tools, &external?/1), do: known ++ [:external], else: known
  end

  defp external?(name) do
    Pepe.MCP.mcp_tool?(name) or Pepe.HttpTools.http_tool?(name) or
      case is_binary(name) && Pepe.Tools.get(name) do
        mod when is_atom(mod) and mod not in [nil, false] -> not String.starts_with?(inspect(mod), "Pepe.Tools.")
        _ -> false
      end
  end

  @doc "Whether a power is one the page warns about when outside people can get to it."
  def sensitive?(power), do: power in @sensitive

  # --- links ---------------------------------------------------------------------------

  defp message_links(agent, names) do
    for ref <- agent.can_message, to = resolve(ref, names), to != nil, to != agent.name do
      %{from: agent.name, to: to, kind: message_kind(agent, to)}
    end
  end

  defp message_kind(agent, to) do
    cond do
      Enum.any?(agent.tools, &(&1 in ~w(send_to_agent switch_agent board))) and Project.same_scope?(agent.name, to) -> :message
      "run_graph" in agent.tools -> :message
      "delegate" in agent.tools -> :delegate
      true -> :unused
    end
  end

  # Only an explicit list is worth drawing: nil means "itself", which is not a link.
  defp manage_links(%{can_manage: nil}, _agents), do: []

  defp manage_links(agent, agents) do
    if Enum.any?(agent.tools, &(&1 in ~w(manage_agent manage_channel))) do
      for other <- agents, other.name != agent.name, Config.can_manage?(agent, other.name) do
        %{from: agent.name, to: other.name, kind: :manage}
      end
    else
      []
    end
  end

  # A ref may be a handle, a bare name or an id; `nil` when it points at nobody.
  defp resolve(ref, names) do
    cond do
      ref in [nil, ""] -> nil
      MapSet.member?(names, ref) -> ref
      agent = Config.get_agent(ref) -> agent.name
      true -> nil
    end
  end

  # --- entry points --------------------------------------------------------------------

  defp entries(agents) do
    names = MapSet.new(agents, & &1.name)
    default = Config.default_agent_name()

    (telegram_entries(default) ++ webhook_entries(default) ++ bound_entries() ++ key_entries() ++ job_entries())
    |> Enum.group_by(fn {ref, _} -> resolve(ref, names) end, &elem(&1, 1))
    |> Map.delete(nil)
    |> Map.new(fn {agent, found} -> {agent, merge(found)} end)
  end

  # One line per channel: the same agent may be stored by name in one place and by handle in
  # another, which would otherwise list it twice.
  defp merge(entries) do
    entries
    |> Enum.group_by(&Map.delete(&1, :count))
    |> Enum.map(fn {entry, same} -> Map.put(entry, :count, Enum.sum_by(same, & &1.count)) end)
    |> Enum.sort_by(&{Enum.find_index(@entry_order, fn kind -> kind == &1.kind end), &1.name})
  end

  defp telegram_entries(default) do
    for bot <- Config.telegram_bots(), bot["enabled"] != false, token?(bot["bot_token"]) do
      open? = open_bot?(bot)
      # The gateway's own rule for who may run operator commands.
      operator? = open? and (bot["trainers"] == nil or "*" in List.wrap(bot["trainers"]))
      # With no trainers named, whoever is allowed to talk may also answer the permission prompt.
      anyone_approves? = List.wrap(bot["trainers"]) == [] or "*" in List.wrap(bot["trainers"])
      switch? = operator? and bot["agent_switch_locked"] != true
      entry = %{entry(:telegram, bot["name"], open?) | operator?: operator?, switch?: switch?, anyone_approves?: anyone_approves?}
      {bot["agent"] || default, entry}
    end
  end

  # A fresh config carries `${TELEGRAM_BOT_TOKEN}` whether or not anyone set it: with the
  # variable empty there is no bot. A vault reference is not resolved here (that runs a
  # command), so it counts as set.
  defp token?(token) when token in [nil, ""], do: false

  defp token?(token) do
    case Regex.run(~r/\A\$\{([A-Z0-9_]+)\}\z/, token) do
      [_, var] -> System.get_env(var) not in [nil, ""]
      nil -> true
    end
  end

  # Mirrors the gateway's own gate: empty lists mean "anyone" unless approval is required.
  defp open_bot?(bot) do
    bot["require_approval"] != true and List.wrap(bot["allowed_users"]) == [] and List.wrap(bot["allowed_chats"]) == []
  end

  defp webhook_entries(default) do
    for {slug, hook} <- Config.webhooks(), hook["enabled"] != false do
      open? = open_hook?(hook)
      entry = %{entry(:webhook, "#{hook["provider"]}: #{slug}", open?) | switch?: open? and hook_switch?(hook)}
      {hook["agent"] || default, entry}
    end
  end

  defp open_hook?(%{"mode" => "admin"} = hook),
    do: List.wrap(hook["allowed_numbers"]) == [] and hook["provider"] not in @workspace_chats

  defp open_hook?(_hook), do: true

  # Slash commands only exist in admin mode, and with no trainers named every sender may
  # run `/agent` (`Pepe.Webhooks.learn?/2`).
  defp hook_switch?(hook) do
    hook["mode"] == "admin" and Map.get(hook, "commands", true) != false and hook["agent_switch_locked"] != true and
      hook["trainers"] in [nil, ["*"]]
  end

  # A conversation moved to another agent (`/agent`, a bound topic) is answered by that one.
  # On a webhook channel that conversation is the outside person's, so it is as open as the
  # channel. A bound Telegram chat or topic is one particular chat, usually the team's own;
  # a stranger moving their own chat with `/agent` is already counted on the bot itself.
  defp bound_entries do
    open = for {_, hook} <- Config.webhooks(), hook["enabled"] != false, open_hook?(hook), do: hook["provider"]

    (Config.load()["channel_agents"] || %{})
    |> Enum.frequencies_by(fn {key, agent} -> {agent, key |> String.split(":") |> hd()} end)
    |> Enum.map(fn {{agent, surface}, count} -> {agent, %{entry(:bound, surface, surface in open) | count: count}} end)
  end

  defp key_entries do
    for token <- Config.api_tokens(), token["agent"] not in [nil, ""] do
      widget? = token["kind"] == "widget"
      {token["agent"], entry(if(widget?, do: :widget, else: :api), token["label"] || token["id"], widget?)}
    end
  end

  defp job_entries do
    crons = for c <- Config.crons(), c.enabled, do: {c.agent, :schedule}
    # Watches live in the database, which is not up everywhere a config change happens
    # (a one-off command), and the warning after such a change must not fail for it.
    stored = if Process.whereis(Pepe.Repo), do: Config.watches(), else: []
    watches = for w <- stored, w.state == "pending", do: {w.agent, :watch}

    (crons ++ watches)
    |> Enum.frequencies()
    |> Enum.map(fn {{agent, kind}, count} -> {agent, %{entry(kind, nil, false) | count: count}} end)
  end

  defp entry(kind, name, public?),
    do: %{kind: kind, name: name, public?: public?, operator?: false, switch?: false, anyone_approves?: false, count: 1}

  # --- findings ------------------------------------------------------------------------

  defp findings(nodes, links) do
    by_name = Map.new(nodes, &{&1.name, &1})
    routes = links |> Enum.filter(&(&1.kind == :message)) |> Enum.group_by(& &1.from, & &1.to)

    Enum.flat_map(Enum.sort_by(nodes, & &1.name), fn node ->
      # The most permissive open channel speaks for the agent.
      case node.entries |> Enum.filter(& &1.public?) |> Enum.sort_by(&{not &1.switch?, not &1.operator?}) do
        [] -> []
        [entry | _] -> finding(node, entry, routes, by_name)
      end
    end)
  end

  defp finding(node, entry, routes, by_name) do
    reached = risky_paths(node.name, routes, by_name)
    seen = MapSet.new(reached, &List.last(&1.path))

    switched =
      for {name, other} <- Enum.sort(by_name),
          entry.switch?,
          # `/agent` never leaves the channel's project.
          Project.same_scope?(name, node.name),
          not MapSet.member?(seen, name),
          powers = Enum.filter(other.powers, &sensitive?/1),
          powers != [] do
        %{path: [name], powers: powers, switch?: true}
      end

    case reached ++ switched do
      [] ->
        []

      paths ->
        unasked? = entry.operator? or Enum.any?(paths, &runs_unasked?(&1.path, entry, by_name))
        [%{agent: node.name, entry: entry, level: if(unasked?, do: :unasked, else: :waits), paths: paths}]
    end
  end

  # Whether any sensitive tool it actually has holds a standing approval.
  defp unasked?(agent) do
    sensitive = Enum.flat_map(@sensitive, &@powers[&1])
    held = Enum.filter(agent.tools, &(&1 in sensitive))
    Enum.any?(List.wrap(agent.auto_approve), fn grant -> held != [] and (grant == "*" or hd(String.split(grant, ":")) in held) end)
  end

  # What arrives on a webhook is untrusted, which suspends standing approvals all the way
  # down the chain, unless an agent on it is marked to act on such content.
  defp runs_unasked?(path, entry, by_name) do
    by_name[List.last(path)].unasked? and (entry.kind not in [:webhook, :bound] or Enum.any?(path, &by_name[&1].trusts?))
  end

  # Breadth first, so each agent is reported once, by its shortest path.
  defp risky_paths(start, routes, by_name) do
    walk([[start]], MapSet.new([start]), routes, [])
    |> Enum.flat_map(fn path ->
      case Enum.filter(by_name[List.last(path)].powers, &sensitive?/1) do
        [] -> []
        powers -> [%{path: path, powers: powers, switch?: false}]
      end
    end)
  end

  defp walk([], _seen, _routes, found), do: Enum.reverse(found)

  defp walk([path | queue], seen, routes, found) do
    next = routes |> Map.get(List.last(path), []) |> Enum.reject(&MapSet.member?(seen, &1))

    walk(
      queue ++ Enum.map(next, &(path ++ [&1])),
      Enum.reduce(next, seen, &MapSet.put(&2, &1)),
      routes,
      [path | found]
    )
  end
end
