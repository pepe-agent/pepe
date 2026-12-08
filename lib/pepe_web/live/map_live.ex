defmodule PepeWeb.MapLive do
  @moduledoc """
  The agent map: every agent as a card (with the places it gets messages from and what it is
  able to do), the links between them drawn as lines, and a warning on top for any path that
  lets somebody outside the team reach an agent with real power.

  Layout is computed here and drawn as plain SVG under absolutely placed cards: no chart
  library and no JavaScript. Read-only over `Pepe.AgentMap`.
  """
  use PepeWeb, :live_view
  use Gettext, backend: Pepe.Gettext

  import PepeWeb.DashUI
  import PepeWeb.DashData
  import PepeWeb.MapPanels, only: [short: 1, entry_icon: 1, entry_label: 1]

  alias Pepe.AgentMap
  alias Pepe.Config
  alias Pepe.Project
  alias Pepe.Tools
  alias PepeWeb.MapPanels
  alias Phoenix.LiveView.JS

  @card_w 268
  @head_h 74
  @row_h 24
  # A badge: its letters (monospace, tracked out), padding, and the space to the next one.
  @badge_char_w 8
  @badge_pad 14
  @badge_gap 4
  # A card's side padding and borders.
  @card_inset 30
  @gap_x 128
  @gap_y 22
  @pad 24
  @lane_h 16

  @impl true
  def mount(params, _session, socket) do
    {:ok,
     socket
     |> assign(
       page_title: "Pepe: Map",
       scope: params["scope"] || "all",
       projects: Config.project_slugs(),
       new_project: false,
       focus: nil,
       show_manage: false,
       show_off: false,
       view: "map",
       tool: "",
       tool_names: Tools.names()
     )
     |> load()}
  end

  defp load(socket), do: socket |> assign(map: AgentMap.build()) |> draw()

  # Everything on screen follows from the map, the scope, the focused agent and the toggle.
  defp draw(%{assigns: a} = socket) do
    links = Enum.filter(a.map.links, &(a.show_manage or &1.kind != :manage))
    inside = a.map.agents |> Enum.filter(&inside?(&1.name, a.scope)) |> MapSet.new(& &1.name)

    # An agent from another project still shows when one in view is linked to it.
    shown =
      Enum.reduce(a.map.links, inside, fn l, acc ->
        cond do
          MapSet.member?(inside, l.from) -> MapSet.put(acc, l.to)
          MapSet.member?(inside, l.to) -> MapSet.put(acc, l.from)
          true -> acc
        end
      end)

    agents = Enum.filter(a.map.agents, &MapSet.member?(shown, &1.name))
    links = Enum.filter(links, &(MapSet.member?(shown, &1.from) and MapSet.member?(shown, &1.to)))
    findings = Enum.filter(a.map.findings, &MapSet.member?(inside, &1.agent))
    focus = if a.focus && MapSet.member?(shown, a.focus), do: a.focus

    {cards, width, height} = layout(agents, links)

    assign(socket,
      cards: cards,
      width: width,
      height: height,
      links: links,
      lines: lines(links, cards, open_edges(agents, links), focus),
      findings: findings,
      focus: focus,
      near: near(focus, links),
      agents: agents
    )
  end

  # Handles are always qualified, so "root" means the default project's slug.
  defp inside?(_name, "all"), do: true
  defp inside?(name, "root"), do: Project.of(name) in [nil, Config.default_project_slug()]
  defp inside?(name, project), do: Project.of(name) == project

  # --- layout --------------------------------------------------------------------------

  # Columns by how far down a chain of "can message" an agent sits, so a path reads left to
  # right. A link that closes a loop is ignored for placing, and drawn backwards.
  defp layout(agents, links) do
    preds = links |> Enum.reject(&(&1.kind == :manage)) |> Enum.group_by(& &1.to, & &1.from)

    {depths, _} = Enum.map_reduce(agents, %{}, fn a, memo -> depth(a.name, preds, [], memo) end)

    columns =
      agents
      |> Enum.zip(depths)
      |> Enum.group_by(&elem(&1, 1), &elem(&1, 0))
      |> Enum.sort_by(&elem(&1, 0))

    # Room above the cards, one corridor for each link that skips a column.
    top = @pad + length(skips(links, Map.new(Enum.zip(Enum.map(agents, & &1.name), depths)))) * @lane_h

    {cards, _} =
      columns
      |> Enum.with_index()
      |> Enum.reduce({%{}, 0}, fn {{_depth, column}, i}, {cards, tallest} ->
        {cards, y} =
          column
          |> Enum.sort_by(&order_key(&1, preds, cards))
          |> Enum.reduce({cards, top}, fn agent, {cards, y} ->
            h = card_height(agent)
            card = Map.merge(agent, %{x: @pad + i * (@card_w + @gap_x), y: y, h: h})
            {Map.put(cards, agent.name, card), y + h + @gap_y}
          end)

        {cards, max(tallest, y)}
      end)

    width = @pad * 2 + max(length(columns), 1) * (@card_w + @gap_x) - @gap_x
    height = cards |> Map.values() |> Enum.map(&(&1.y + &1.h)) |> Enum.max(fn -> 0 end)
    {cards, width, height + @pad}
  end

  defp skips(links, depths), do: Enum.filter(links, &(abs(depths[&1.to] - depths[&1.from]) > 1))

  defp depth(name, preds, path, memo) do
    case memo do
      %{^name => d} ->
        {d, memo}

      _ ->
        # A plain list: a chain of agents is short, and it is what stops a loop.
        path = [name | path]

        {d, memo} =
          preds
          |> Map.get(name, [])
          |> Enum.reject(&(&1 in path))
          |> Enum.reduce({0, memo}, fn from, {best, memo} ->
            {d, memo} = depth(from, preds, path, memo)
            {max(best, d + 1), memo}
          end)

        {d, Map.put(memo, name, d)}
    end
  end

  # Near whoever points at it; agents with nothing placed yet go by "gets messages", then name.
  defp order_key(agent, preds, cards) do
    case for(p <- Map.get(preds, agent.name, []), c = cards[p], do: c.y) do
      [] -> {0, if(agent.entries == [], do: 1, else: 0), agent.name}
      ys -> {1, Enum.sum(ys) / length(ys), agent.name}
    end
  end

  # The lines are drawn from these sizes, so a card's height is worked out here, not by the
  # browser: the badges wrap by the width of their (translated) text.
  defp card_height(agent), do: @head_h + length(agent.entries) * @row_h + badge_rows(agent.powers) * @row_h + 6

  defp badge_rows(powers) do
    powers
    |> Enum.reduce({0, 0}, fn power, {rows, used} ->
      width = String.length(power_label(power)) * @badge_char_w + @badge_pad
      fits? = rows > 0 and used + @badge_gap + width <= @card_w - @card_inset
      if fits?, do: {rows, used + @badge_gap + width}, else: {rows + 1, width}
    end)
    |> elem(0)
  end

  # Every link somebody outside can travel: all that follow from an agent with an open
  # channel, whatever waits at the other end. The warnings on top say which ends matter.
  defp open_edges(agents, links) do
    routes = links |> Enum.filter(&(&1.kind == :message)) |> Enum.group_by(& &1.from, & &1.to)
    open = for a <- agents, Enum.any?(a.entries, & &1.public?), do: a.name
    travel(open, MapSet.new(open), routes, MapSet.new())
  end

  defp travel([], _seen, _routes, edges), do: edges

  defp travel([from | queue], seen, routes, edges) do
    next = Map.get(routes, from, [])
    new = Enum.reject(next, &MapSet.member?(seen, &1))

    travel(
      queue ++ new,
      Enum.reduce(new, seen, &MapSet.put(&2, &1)),
      routes,
      Enum.reduce(next, edges, &MapSet.put(&2, {from, &1}))
    )
  end

  defp lines(links, cards, risky, focus) do
    column = fn name -> div(cards[name].x - @pad, @card_w + @gap_x) end
    lanes = links |> skips(Map.new(cards, fn {name, _} -> {name, column.(name)} end)) |> Enum.with_index() |> Map.new()

    links
    |> Enum.map(fn l ->
      risk? = l.kind == :message and MapSet.member?(risky, {l.from, l.to})
      dim? = focus != nil and focus not in [l.from, l.to]
      lane = lanes[l] && @pad / 2 + lanes[l] * @lane_h
      %{d: curve(cards[l.from], cards[l.to], l.kind, lane), kind: l.kind, risk?: risk?, dim?: dim?}
    end)
    # Warnings on top of everything else.
    |> Enum.sort_by(& &1.risk?)
  end

  # `lane` is the height of the corridor above the cards, for a link that skips a column.
  defp curve(from, to, kind, lane) do
    shift = if kind == :manage, do: 14, else: 0
    {y1, y2} = {from.y + 30 + shift, to.y + 30 + shift}
    # +1 runs left to right, -1 back the other way.
    dir = if to.x > from.x, do: 1, else: -1
    x1 = if dir == 1, do: from.x + @card_w, else: from.x
    x2 = if dir == 1, do: to.x - 5, else: to.x + @card_w + 5
    half = dir * div(@gap_x, 2)

    cond do
      # Same column: loop out to the left of both.
      from.x == to.x ->
        "M #{from.x} #{y1} C #{from.x - 60} #{y1}, #{to.x - 60} #{y2}, #{to.x - 5} #{y2}"

      lane ->
        "M #{x1} #{y1} C #{x1 + half} #{y1}, #{x1} #{lane}, #{x1 + half * 2} #{lane} " <>
          "L #{x2 - half * 2} #{lane} C #{x2} #{lane}, #{x2 - half} #{y2}, #{x2} #{y2}"

      true ->
        "M #{x1} #{y1} C #{x1 + half} #{y1}, #{x2 - half} #{y2}, #{x2} #{y2}"
    end
  end

  defp near(nil, _links), do: nil

  defp near(focus, links) do
    for l <- links, focus in [l.from, l.to], name <- [l.from, l.to], into: MapSet.new([focus]), do: name
  end

  # --- events --------------------------------------------------------------------------

  @impl true
  def handle_event("focus", %{"agent" => name}, socket) do
    focus = if socket.assigns.focus != name, do: name
    {:noreply, socket |> assign(focus: focus) |> draw()}
  end

  def handle_event("close", _p, socket), do: {:noreply, socket |> assign(focus: nil) |> draw()}

  def handle_event("toggle_off", _p, socket), do: {:noreply, assign(socket, show_off: !socket.assigns.show_off)}

  def handle_event("view", %{"tab" => tab}, socket) when tab in ~w(map table), do: {:noreply, assign(socket, view: tab)}

  def handle_event("highlight", %{"tool" => tool}, socket), do: {:noreply, assign(socket, tool: tool)}

  def handle_event("toggle_manage", _p, socket),
    do: {:noreply, socket |> assign(show_manage: !socket.assigns.show_manage) |> draw()}

  def handle_event("refresh", _p, socket), do: {:noreply, load(socket)}

  def handle_event("set_scope", params, socket), do: {:noreply, set_scope(socket, params, "/map")}

  def handle_event("toggle_new_project", _p, socket),
    do: {:noreply, assign(socket, new_project: !socket.assigns.new_project)}

  def handle_event("project_add", params, socket), do: {:noreply, add_project(socket, params)}

  # --- view ----------------------------------------------------------------------------

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.flash_group flash={@flash} />
    <div class={shell_cls()}>
      <.sidebar active="map" scope={@scope} projects={@projects} new_project={@new_project} />
      <main class={["flex min-w-0 flex-1 flex-col transition-[padding] duration-200", @focus && "xl:pr-[26rem]"]}>
        <.view_header active="map"
          icon="🗺️"
          title={gettext("Agent map")}
          desc={gettext("Who talks to whom. Each card shows where an agent gets messages from and what it is able to do. Click one to follow its links.")}
        >
          <button :if={@view == "map"} phx-click="toggle_manage" aria-pressed={to_string(@show_manage)} class={[btn_ghost(), @show_manage && "!border-teal-ink/60 !text-teal-ink"]}>
            {gettext("Who can edit whom")}
          </button>
          <button phx-click="refresh" class={btn_ghost()}>{gettext("Refresh")}</button>
        </.view_header>

        <div class="page-body flex-1 space-y-4 overflow-y-auto px-4 pb-8 pt-1 sm:px-8 xl:px-14">
          <.empty_state :if={@cards == %{}}>{gettext("No agents here yet.")}</.empty_state>

          <.warnings :if={@cards != %{}} findings={@findings} />

          <.notes :if={@cards != %{}} map={@map} cards={@cards} />

          <.tabs :if={@cards != %{}} active={@view} event="view" tabs={[{"map", gettext("Picture")}, {"table", gettext("Compare")}]}>
            <:actions>
              <.tool_picker :if={@view == "map"} agents={@agents} tool={@tool} />
            </:actions>
          </.tabs>

          <MapPanels.compare :if={@cards != %{} and @view == "table"} agents={@agents} tool_names={@tool_names} show_off={@show_off} />

          <div :if={@cards != %{} and @view == "map"} class="flex flex-wrap items-center gap-x-6 gap-y-2 text-xs text-zinc-500">
            <.legend class="border-orange-400">{gettext("can send messages to")}</.legend>
            <.legend class="border-red-400">{gettext("path open to outside people")}</.legend>
            <.legend class="border-dashed border-zinc-600">{gettext("hands off small jobs, or allowed but unused")}</.legend>
            <.legend :if={@show_manage} class="border-dotted border-teal-ink">{gettext("can edit")}</.legend>
          </div>

          <div :if={@cards != %{} and @view == "map"} class="overflow-auto rounded-[14px] border border-zinc-800 bg-[radial-gradient(circle,rgb(255_255_255/.05)_1px,transparent_1px)] bg-[length:22px_22px]">
            <div class="relative mx-auto" style={"width:#{@width}px;height:#{@height}px"}>
              <svg width={@width} height={@height} class="absolute inset-0 z-0" aria-hidden="true">
                <defs>
                  <marker :for={{id, cls} <- [{"message", "fill-orange-400"}, {"risk", "fill-red-400"}, {"quiet", "fill-zinc-600"}, {"manage", "fill-teal-ink"}]}
                    id={"arrow-#{id}"} viewBox="0 0 10 10" refX="5" refY="5" markerUnits="userSpaceOnUse" markerWidth="11" markerHeight="11" orient="auto-start-reverse">
                    <path d="M 0 0 L 10 5 L 0 10 z" class={cls} />
                  </marker>
                </defs>
                <path
                  :for={l <- @lines}
                  d={l.d}
                  fill="none"
                  marker-end={"url(#arrow-#{marker(l)})"}
                  class={["transition-opacity duration-200", line_cls(l), l.dim? && "opacity-10"]}
                />
              </svg>

              <.agent_card
                :for={{name, c} <- @cards}
                card={c}
                width={268}
                focused={@focus == name}
                dim={(@near != nil and not MapSet.member?(@near, name)) or (@tool != "" and @tool not in c.tools)}
                risk={Enum.any?(@findings, &(&1.agent == name))}
              />
            </div>
          </div>

        </div>
      </main>
      <MapPanels.drawer :if={@focus} agent={@cards[@focus]} agents={@agents} tool_names={@tool_names} show_off={@show_off} />
    </div>
    """
  end

  attr :agents, :list, required: true
  attr :tool, :string, required: true

  # A small panel of chips rather than a native select, whose list of every tool fills the
  # screen. Only tools somebody has: highlighting one nobody holds would just dim everything.
  defp tool_picker(assigns) do
    used = assigns.agents |> Enum.flat_map(& &1.tools) |> Enum.uniq() |> Enum.sort()
    assigns = assign(assigns, groups: AgentMap.categories(used))

    ~H"""
    <div class="relative pb-2">
      <button
        type="button"
        phx-click={JS.toggle(to: "#map-tools")}
        aria-controls="map-tools"
        class={[
          "inline-flex h-8 items-center gap-1.5 rounded-lg border px-2.5 text-[13px] transition",
          (@tool == "" && "border-zinc-800 text-zinc-400 hover:border-zinc-600 hover:text-zinc-100") || "border-orange-400/60 text-orange-300"
        ]}
      >
        <.icon name="hero-magnifying-glass" class="size-3.5" />
        <span :if={@tool == ""}>{gettext("Who has a tool?")}</span>
        <span :if={@tool != ""} class="font-mono">{@tool}</span>
      </button>
      <div
        id="map-tools"
        phx-click-away={JS.hide(to: "#map-tools")}
        class="absolute right-0 top-9 z-20 hidden max-h-80 w-80 overflow-y-auto rounded-xl border border-zinc-800 bg-zinc-950 p-3 shadow-2xl shadow-black/50"
      >
        <button :if={@tool != ""} phx-click={JS.hide(to: "#map-tools") |> JS.push("highlight", value: %{tool: ""})} class="mb-2 text-xs text-orange-400 hover:text-orange-300">
          {gettext("Clear")}
        </button>
        <div :for={{category, names} <- @groups} class="mb-2.5 last:mb-0">
          <div class="mb-1 text-[11px] text-zinc-500">{MapPanels.category_label(category)}</div>
          <div class="flex flex-wrap gap-1">
            <button
              :for={name <- names}
              phx-click={JS.hide(to: "#map-tools") |> JS.push("highlight", value: %{tool: name})}
              aria-pressed={to_string(name == @tool)}
              class={[
                "rounded-md border px-1.5 py-0.5 font-mono text-[11.5px] transition",
                (name == @tool && "border-orange-400/60 bg-orange-400/10 text-orange-200") || "border-zinc-800 text-zinc-300 hover:border-zinc-600"
              ]}
            >
              {name}
            </button>
          </div>
        </div>
      </div>
    </div>
    """
  end

  attr :class, :string, required: true
  slot :inner_block, required: true

  defp legend(assigns) do
    ~H"""
    <span class="inline-flex items-center gap-2"><span class={["w-6 border-t-2", @class]}></span>{render_slot(@inner_block)}</span>
    """
  end

  attr :findings, :list, required: true

  defp warnings(%{findings: []} = assigns) do
    ~H"""
    <div class="flex items-center gap-3 rounded-[14px] border border-teal-ink/30 bg-teal-ink/5 px-4 py-3 text-sm text-zinc-300">
      <.icon name="hero-shield-check" class="size-5 shrink-0 text-teal-ink" />
      {gettext("No channel open to outside people leads to an agent with a terminal, a database or settings. This reads the configuration, not the agents' instructions.")}
    </div>
    """
  end

  defp warnings(assigns) do
    ~H"""
    <div class="grid items-start gap-3 lg:grid-cols-2">
      <div
        :for={f <- Enum.sort_by(@findings, &(&1.level != :unasked))}
        class={["rounded-[14px] border px-4 py-3.5", (f.level == :unasked && "border-red-500/40 bg-red-500/[.06]") || "border-orange-400/35 bg-orange-400/[.05]"]}
      >
        <div class="flex items-start gap-3">
          <.icon name="hero-exclamation-triangle" class={["mt-0.5 size-5 shrink-0", (f.level == :unasked && "text-red-400") || "text-orange-400"]} />
          <div class="min-w-0 space-y-2">
            <div class="text-sm font-medium text-zinc-100">
              {gettext("Anyone on %{channel} can talk to %{agent}", channel: entry_label(f.entry), agent: short(f.agent))}
            </div>
            <div class="text-xs text-zinc-500">{level_note(f)}</div>
            <div :for={p <- f.paths} class="flex flex-wrap items-center gap-1.5 text-sm text-zinc-400">
              <span :if={p.switch?} class="font-mono text-xs text-red-300" title={gettext("The person can switch to this agent themselves.")}>/agent</span>
              <%= for {step, i} <- Enum.with_index(p.path) do %>
                <.icon :if={i > 0 or p.switch?} name="hero-arrow-long-right" class="size-4 text-red-400" />
                <button phx-click="focus" phx-value-agent={step} class="rounded-md bg-zinc-800 px-1.5 py-0.5 text-zinc-200 transition hover:bg-zinc-700">{short(step)}</button>
              <% end %>
              <span>{gettext("which has: %{powers}", powers: Enum.map_join(p.powers, ", ", &power_label/1))}</span>
            </div>
          </div>
        </div>
      </div>
    </div>
    """
  end

  defp level_note(%{level: :waits}), do: gettext("Sensitive actions would stop and wait for approval.")
  defp level_note(%{entry: %{operator?: true}}), do: gettext("Whoever writes can approve the actions themselves.")
  defp level_note(_), do: gettext("At least one of these runs actions with nobody approving.")

  attr :map, :map, required: true
  attr :cards, :map, required: true

  # Things that are not a path, but would be missed by reading the picture alone.
  defp notes(assigns) do
    broken = for {name, c} <- assigns.cards, ref <- c.broken, do: {name, ref}
    # A terminal nobody approves can rewrite Pepe's own configuration, lines or no lines.
    unbound = for {name, c} <- assigns.cards, c.unasked?, :terminal in c.powers, do: short(name)

    approvers =
      for {_, c} <- assigns.cards, %{kind: :telegram, anyone_approves?: true, public?: false} = e <- c.entries, uniq: true, do: e

    assigns = assign(assigns, broken: Enum.sort(broken), unbound: Enum.sort(unbound), approvers: approvers)

    ~H"""
    <ul :if={@map.open_keys > 0 or @broken != [] or @unbound != [] or @approvers != []} class="space-y-1 text-sm text-zinc-400">
      <li :if={@unbound != []} class="flex gap-2">
        <.icon name="hero-command-line" class="mt-0.5 size-4 shrink-0 text-red-400" />
        {gettext("Terminal with no approval: %{agents}. The lines do not hold them back, since from a terminal an agent can change Pepe's own configuration.", agents: Enum.join(@unbound, ", "))}
      </li>
      <li :for={e <- @approvers} class="flex gap-2">
        <.icon name="hero-hand-thumb-up" class="mt-0.5 size-4 shrink-0 text-orange-400" />
        {gettext("%{channel}: no trainers named, so anyone allowed to talk there can also approve actions.", channel: entry_label(e))}
      </li>
      <li :if={@map.open_keys > 0} class="flex gap-2">
        <.icon name="hero-key" class="mt-0.5 size-4 shrink-0 text-zinc-500" />
        {ngettext("1 API key can talk to more than one agent.", "%{count} API keys can talk to more than one agent.", @map.open_keys)}
      </li>
      <li :for={{name, ref} <- @broken} class="flex gap-2">
        <.icon name="hero-link-slash" class="mt-0.5 size-4 shrink-0 text-orange-400" />
        {gettext("%{agent} lists %{name}, and there is no such agent.", agent: short(name), name: ref)}
      </li>
    </ul>
    """
  end

  attr :card, :map, required: true
  attr :width, :integer, required: true
  attr :focused, :boolean, required: true
  attr :dim, :boolean, required: true
  attr :risk, :boolean, required: true

  defp agent_card(assigns) do
    ~H"""
    <button
      type="button"
      phx-click="focus"
      phx-value-agent={@card.name}
      aria-pressed={to_string(@focused)}
      style={"left:#{@card.x}px;top:#{@card.y}px;width:#{@width}px;height:#{@card.h}px"}
      class={[
        "absolute z-10 flex flex-col overflow-hidden rounded-[14px] border bg-zinc-900 px-3.5 py-3 text-left shadow-lg shadow-black/20 transition duration-200 hover:-translate-y-0.5 hover:border-zinc-600",
        cond do
          @focused -> "border-orange-400 ring-2 ring-orange-400/25"
          @risk -> "border-red-500/50"
          true -> "border-zinc-800"
        end,
        @dim && "brightness-[.45] saturate-50"
      ]}
    >
      <span class="flex items-center gap-2.5">
        <span class={["flex size-9 shrink-0 items-center justify-center rounded-[10px] text-sm font-semibold", (@risk && "bg-red-500/15 text-red-300") || "bg-orange-400/10 text-orange-300"]}>
          {initials(@card.name)}
        </span>
        <span class="min-w-0">
          <span class="block truncate text-[15px] font-semibold text-zinc-100">{short(@card.name)}</span>
          <span class="flex items-center gap-2 text-xs text-zinc-500">
            <span class="truncate">{gettext("Project: %{project}", project: Project.of(@card.name))}</span>
            <span :if={@card.unasked?} title={gettext("Runs sensitive actions without asking for your approval.")} class="shrink-0 rounded-[4px] bg-red-500/15 px-1.5 text-[11px] font-medium text-red-300">{gettext("runs unasked")}</span>
          </span>
        </span>
      </span>
      <span class="mt-2.5 block">
        <span :for={e <- @card.entries} class={["flex h-6 items-center gap-1.5 text-xs", (e.public? && "text-red-300") || "text-zinc-400"]}>
          <.icon name={entry_icon(e)} class="size-3.5 shrink-0" />
          <span class="truncate">{entry_label(e)}</span>
          <span :if={e.public?} class="ml-auto shrink-0 rounded-[4px] border border-red-500/40 px-1 font-mono text-[9.5px] uppercase tracking-[.1em]">{gettext("open")}</span>
        </span>
      </span>
      <span :if={@card.powers != []} class="mt-auto flex flex-wrap gap-1">
        <span :for={p <- @card.powers} class={tag((AgentMap.sensitive?(p) && :warn) || :muted)}>{power_label(p)}</span>
      </span>
    </button>
    """
  end

  defp initials(name), do: name |> short() |> String.slice(0, 2) |> String.upcase()

  defp marker(%{risk?: true}), do: "risk"
  defp marker(%{kind: :message}), do: "message"
  defp marker(%{kind: :manage}), do: "manage"
  defp marker(_), do: "quiet"

  defp line_cls(%{risk?: true}), do: "stroke-red-400 stroke-[2.5] [stroke-dasharray:8_6] motion-safe:animate-[map-flow_1s_linear_infinite]"
  defp line_cls(%{kind: :message}), do: "stroke-orange-400/80 stroke-[1.8]"
  defp line_cls(%{kind: :manage}), do: "stroke-teal-ink/70 stroke-[1.4] [stroke-dasharray:2_5]"
  defp line_cls(_), do: "stroke-zinc-600 stroke-[1.4] [stroke-dasharray:6_5]"

  defp power_label(:terminal), do: gettext("terminal")
  defp power_label(:database), do: gettext("database")
  defp power_label(:settings), do: gettext("settings")
  defp power_label(:files), do: gettext("files")
  defp power_label(:external), do: gettext("external")
end
