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
       show_all: false,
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

    {cards, width, height, main} = layout(agents, links)
    marks = %{main: main, risky: open_edges(agents, links), open: open_agents(agents)}
    {lines, hidden} = lines(links, cards, marks, focus, a.show_all)

    assign(socket,
      cards: cards,
      width: width,
      height: height,
      links: links,
      lines: lines,
      hidden: hidden,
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

  # Columns by how many steps an agent is from where a chain starts, so a hub sits on the left
  # with whoever it calls beside it, however many of those call each other or call it back.
  defp layout(agents, links) do
    flow = Enum.reject(links, &(&1.kind == :manage))
    {depths, main} = spread(agents, flow)
    preds = Enum.group_by(flow, & &1.to, & &1.from)

    columns =
      agents
      |> Enum.group_by(&depths[&1.name])
      |> Enum.sort_by(&elem(&1, 0))

    # Room above the cards, one corridor for each link that skips a column.
    top = @pad + length(Enum.uniq_by(skips(links, depths), &pair/1)) * @lane_h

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
    {cards, width, height + @pad, main}
  end

  defp skips(links, depths), do: Enum.filter(links, &(abs(depths[&1.to] - depths[&1.from]) > 1))

  defp pair(link), do: {link.kind == :manage, Enum.sort([link.from, link.to])}

  # Breadth first from each starting point in turn: `main` keeps, for every agent, the one link
  # that put it in its column. Starting points are, in order: whoever outside people can write
  # to, whoever nothing points at one way, whoever calls the most (then is tied to the most).
  defp spread(agents, flow) do
    routes = Enum.group_by(flow, & &1.from, & &1.to)
    said = MapSet.new(flow, &{&1.from, &1.to})
    called = for l <- flow, not MapSet.member?(said, {l.to, l.from}), into: MapSet.new(), do: l.to
    open = open_agents(agents)
    ties = flow |> Enum.flat_map(&[&1.from, &1.to]) |> Enum.frequencies()

    agents
    |> Enum.map(& &1.name)
    |> Enum.sort_by(
      &{not MapSet.member?(open, &1), MapSet.member?(called, &1), -length(Map.get(routes, &1, [])), -Map.get(ties, &1, 0), &1}
    )
    |> Enum.reduce({%{}, MapSet.new()}, fn root, {depths, main} ->
      if Map.has_key?(depths, root),
        do: {depths, main},
        else: walk([root], Map.put(depths, root, 0), main, routes)
    end)
    |> keep_one(routes)
  end

  defp walk([], depths, main, _routes), do: {depths, main}

  defp walk([from | queue], depths, main, routes) do
    new = routes |> Map.get(from, []) |> Enum.uniq() |> Enum.reject(&Map.has_key?(depths, &1))
    depths = Enum.reduce(new, depths, &Map.put(&2, &1, depths[from] + 1))
    main = Enum.reduce(new, main, &MapSet.put(&2, {from, &1}))
    walk(queue ++ new, depths, main, routes)
  end

  # An agent that only calls ones already placed still gets one line, so it does not look cut off.
  defp keep_one({depths, main}, routes) do
    touched = for {from, to} <- main, name <- [from, to], into: MapSet.new(), do: name
    extra = for {from, [to | _]} <- routes, not MapSet.member?(touched, from), into: main, do: {from, to}
    {depths, extra}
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

  defp open_agents(agents), do: for(a <- agents, Enum.any?(a.entries, & &1.public?), into: MapSet.new(), do: a.name)

  # Every link somebody outside can travel: all that follow from an agent with an open
  # channel, whatever waits at the other end. The warnings on top say which ends matter.
  defp open_edges(agents, links) do
    routes = links |> Enum.filter(&(&1.kind == :message)) |> Enum.group_by(& &1.from, & &1.to)
    open = open_agents(agents)
    travel(MapSet.to_list(open), open, routes, MapSet.new())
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

  # One line per pair of agents, with a head at each end when it goes both ways. Drawing every
  # link at once is unreadable past a handful of agents, so by default only the main ones show,
  # plus whatever leaves a channel open to outside people. Returns the lines and how many pairs
  # are left out.
  defp lines(links, cards, marks, focus, show_all) do
    column = fn name -> div(cards[name].x - @pad, @card_w + @gap_x) end
    pairs = links |> Enum.group_by(&pair/1) |> Enum.sort_by(&elem(&1, 0)) |> Enum.map(&elem(&1, 1))

    lanes =
      pairs
      |> Enum.map(&hd/1)
      |> skips(Map.new(cards, fn {name, _} -> {name, column.(name)} end))
      |> Enum.map(&pair/1)
      |> Enum.with_index()
      |> Map.new()

    {shown, left_out} = Enum.split_with(pairs, &visible?(&1, marks, focus, show_all))

    drawn =
      Enum.map(shown, fn ways ->
        # The way it is drawn: the one that placed the card, else left to right.
        l = Enum.min_by(ways, &{not MapSet.member?(marks.main, {&1.from, &1.to}), cards[&1.from].x > cards[&1.to].x, &1.from})
        risk? = Enum.any?(ways, &(&1.kind == :message and MapSet.member?(marks.risky, {&1.from, &1.to})))
        lane = lanes[pair(l)] && @pad / 2 + lanes[pair(l)] * @lane_h
        d = curve(cards[l.from], cards[l.to], l.kind, lane)
        %{d: d, from: l.from, to: l.to, kind: l.kind, risk?: risk?, both?: match?([_, _ | _], ways)}
      end)

    # Warnings on top of everything else.
    {Enum.sort_by(drawn, & &1.risk?), if(focus, do: 0, else: length(left_out))}
  end

  defp visible?(ways, _marks, focus, _show_all) when focus != nil, do: Enum.any?(ways, &(focus in [&1.from, &1.to]))
  defp visible?(_ways, _marks, _focus, true), do: true

  defp visible?(ways, marks, _focus, _show_all) do
    Enum.any?(ways, fn l ->
      # "Who can edit whom" is asked for, so it is shown whole.
      l.kind == :manage or MapSet.member?(marks.main, {l.from, l.to}) or
        (MapSet.member?(marks.open, l.from) and MapSet.member?(marks.risky, {l.from, l.to}))
    end)
  end

  # `lane` is the height of the corridor above the cards, for a link that skips a column.
  defp curve(%{x: x} = from, %{x: x} = to, kind, _lane) do
    {y1, y2} = ends(from, to, kind)
    # Same column: loop out beside both, to the right in the first column (nothing is left of it).
    {edge, bend, stop} = if x == @pad, do: {x + @card_w, 60, 5}, else: {x, -60, -5}
    "M #{edge} #{y1} C #{edge + bend} #{y1}, #{edge + bend} #{y2}, #{edge + stop} #{y2}"
  end

  defp curve(from, to, kind, lane) do
    {y1, y2} = ends(from, to, kind)
    # +1 runs left to right, -1 back the other way.
    dir = if to.x > from.x, do: 1, else: -1
    x1 = if dir == 1, do: from.x + @card_w, else: from.x
    x2 = if dir == 1, do: to.x - 5, else: to.x + @card_w + 5
    half = dir * div(@gap_x, 2)

    if lane do
      "M #{x1} #{y1} C #{x1 + half} #{y1}, #{x1} #{lane}, #{x1 + half * 2} #{lane} " <>
        "L #{x2 - half * 2} #{lane} C #{x2} #{lane}, #{x2 - half} #{y2}, #{x2} #{y2}"
    else
      "M #{x1} #{y1} C #{x1 + half} #{y1}, #{x2 - half} #{y2}, #{x2} #{y2}"
    end
  end

  defp ends(from, to, kind) do
    shift = if kind == :manage, do: 14, else: 0
    {from.y + 30 + shift, to.y + 30 + shift}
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

  def handle_event("toggle_all", _p, socket),
    do: {:noreply, socket |> assign(show_all: !socket.assigns.show_all) |> draw()}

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
    <.canvas_hook />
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
            <span>{gettext("two arrowheads: both ways")}</span>
            <span :if={@hidden > 0 or @show_all} class="ml-auto inline-flex items-center gap-3">
              <span :if={@hidden > 0}>
                {ngettext("1 link between agents is hidden. Click an agent to see its own.", "%{count} links between agents are hidden. Click an agent to see its own.", @hidden)}
              </span>
              <button phx-click="toggle_all" aria-pressed={to_string(@show_all)} class="text-orange-400 transition hover:text-orange-300">
                {if @show_all, do: gettext("Show only the main ones"), else: gettext("Show all")}
              </button>
            </span>
          </div>

          <div
            :if={@cards != %{} and @view == "map"}
            id="map-canvas"
            phx-hook=".MapCanvas"
            data-scope={@scope}
            style={"height:clamp(420px, #{@height}px, 75dvh)"}
            class="relative cursor-grab touch-none select-none overflow-hidden rounded-[14px] border border-zinc-800 bg-[radial-gradient(circle,rgb(255_255_255/.05)_1px,transparent_1px)] bg-[length:22px_22px]"
          >
            <div data-map-plane data-w={@width} data-h={@height} class="absolute left-0 top-0 origin-top-left" style={"width:#{@width}px;height:#{@height}px"}>
              <svg width={@width} height={@height} class="absolute inset-0 z-0 overflow-visible" aria-hidden="true">
                <defs>
                  <marker :for={{id, cls} <- [{"message", "fill-orange-400"}, {"risk", "fill-red-400"}, {"quiet", "fill-zinc-600"}, {"manage", "fill-teal-ink"}]}
                    id={"arrow-#{id}"} viewBox="0 0 10 10" refX="5" refY="5" markerUnits="userSpaceOnUse" markerWidth="11" markerHeight="11" orient="auto-start-reverse">
                    <path d="M 0 0 L 10 5 L 0 10 z" class={cls} />
                  </marker>
                </defs>
                <g :for={l <- @lines} data-line data-from={l.from} data-to={l.to} data-kind={l.kind} class="map-line">
                  <title>{short(l.from)} {if l.both?, do: "↔", else: "→"} {short(l.to)}</title>
                  <path
                    d={l.d}
                    data-d={l.d}
                    fill="none"
                    marker-end={"url(#arrow-#{marker(l)})"}
                    marker-start={l.both? && "url(#arrow-#{marker(l)})"}
                    class={line_cls(l)}
                  />
                  <%!-- A wide unseen twin, so the pointer does not have to hit a hairline. --%>
                  <path d={l.d} data-d={l.d} fill="none" stroke="transparent" stroke-width="14" pointer-events="stroke" />
                </g>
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
            <div data-map-controls class="absolute bottom-3 right-3 z-20 flex items-center gap-1 rounded-xl border border-zinc-800 bg-zinc-950/95 p-1 shadow-lg shadow-black/40">
              <.zoom_button act="out" icon="hero-minus" label={gettext("Zoom out")} />
              <span id="map-zoom" phx-update="ignore" class="w-11 text-center font-mono text-[11px] text-zinc-400">100%</span>
              <.zoom_button act="in" icon="hero-plus" label={gettext("Zoom in")} />
              <.zoom_button act="fit" icon="hero-viewfinder-circle" label={gettext("Fit to screen")} />
              <.zoom_button act="full" icon="hero-arrows-pointing-out" label={gettext("Full screen")} />
              <.zoom_button act="reset" icon="hero-arrow-uturn-left" label={gettext("Put the cards back")} />
            </div>
          </div>

        </div>
      </main>
      <MapPanels.drawer :if={@focus} agent={@cards[@focus]} agents={@agents} tool_names={@tool_names} show_off={@show_off} />
    </div>
    """
  end

  attr :act, :string, required: true
  attr :icon, :string, required: true
  attr :label, :string, required: true

  defp zoom_button(assigns) do
    ~H"""
    <button type="button" data-map-act={@act} aria-label={@label} title={@label} class="flex size-7 items-center justify-center rounded-lg text-zinc-400 transition hover:bg-zinc-800 hover:text-zinc-100">
      <.icon name={@icon} class="size-4" />
    </button>
    """
  end

  # Drag the background to move around or a card to put it elsewhere (kept in this browser),
  # Ctrl/Cmd/Shift + wheel (or pinch) to zoom. Without a key the wheel scrolls the page as usual, except in full screen, where there is no page and it moves the picture.
  defp canvas_hook(assigns) do
    ~H"""
    <script :type={Phoenix.LiveView.ColocatedHook} name=".MapCanvas">
      const MIN = 0.2, MAX = 2
      const root = document.documentElement
      export default {
        mounted() {
          const el = this.el
          const plane = () => el.querySelector("[data-map-plane]")
          this.x = 0; this.y = 0; this.z = 1
          // Until the person moves or zooms, the picture keeps fitting itself.
          this.follow = true

          // Where the person put cards, by agent; each project filter has its own arrangement.
          const key = () => "pepe:map:" + el.dataset.scope
          const saved = () => {
            try { return JSON.parse(localStorage.getItem(key())) || {} } catch (_e) { return {} }
          }
          const cards = () => [...el.querySelectorAll("[data-card]")]
          const name = (card) => card.getAttribute("phx-value-agent")

          // A line between two cards wherever they are: facing sides, or around the right
          // when one sits above the other.
          const curve = (a, b, drop) => {
            const w = a.w, y1 = a.y + 30 + drop, y2 = b.y + 30 + drop
            const [x1, x2, c1, c2] =
              b.x >= a.x + w ? [a.x + w, b.x - 5, 1, -1] :
              b.x + w <= a.x ? [a.x, b.x + w + 5, -1, 1] :
              [a.x + w, b.x + w + 5, 1, 1]
            const bend = c1 === c2 ? 60 + Math.abs(x2 - x1) : Math.max(40, Math.abs(x2 - x1) / 2)
            return `M ${x1} ${y1} C ${x1 + c1 * bend} ${y1}, ${x2 + c2 * bend} ${y2}, ${x2} ${y2}`
          }

          // The server draws its own arrangement; this lays the person's over it.
          this.place = (moved = saved()) => {
            const at = {}
            for (const card of cards()) {
              const spot = moved[name(card)] || {x: +card.dataset.x, y: +card.dataset.y}
              card.style.left = spot.x + "px"
              card.style.top = spot.y + "px"
              at[name(card)] = {x: spot.x, y: spot.y, w: card.offsetWidth}
            }
            for (const line of el.querySelectorAll("[data-line]")) {
              const {from, to, kind} = line.dataset
              const free = moved[from] || moved[to]
              for (const path of line.querySelectorAll("path")) {
                path.setAttribute("d", free ? curve(at[from], at[to], kind === "manage" ? 14 : 0) : path.dataset.d)
              }
            }
            el.querySelector("[data-map-act=reset]").hidden = !cards().some((c) => moved[name(c)])
          }

          // What has to fit on screen: the server's drawing, or the cards where they are now.
          const bounds = () => {
            const p = plane(), moved = saved()
            if (!cards().some((c) => moved[name(c)])) return {x: 0, y: 0, w: +p.dataset.w, h: +p.dataset.h}
            const left = Math.min(...cards().map((c) => c.offsetLeft)) - 24
            const top = Math.min(...cards().map((c) => c.offsetTop)) - 24
            return {
              x: left,
              y: top,
              w: Math.max(...cards().map((c) => c.offsetLeft + c.offsetWidth)) + 24 - left,
              h: Math.max(...cards().map((c) => c.offsetTop + c.offsetHeight)) + 24 - top
            }
          }

          this.apply = () => {
            plane().style.transform = `translate(${this.x}px, ${this.y}px) scale(${this.z})`
            el.querySelector("#map-zoom").textContent = Math.round(this.z * 100) + "%"
          }
          this.fit = () => {
            const {x, y, w, h} = bounds()
            if (!w || !h || !el.clientWidth) return
            this.z = Math.max(MIN, Math.min(1, el.clientWidth / w, el.clientHeight / h))
            this.x = (el.clientWidth - w * this.z) / 2 - x * this.z
            this.y = Math.max(0, (el.clientHeight - h * this.z) / 2) - y * this.z
            this.apply()
          }
          const zoom = (z, px, py) => {
            const next = Math.min(MAX, Math.max(MIN, z))
            this.x = px - (px - this.x) * (next / this.z)
            this.y = py - (py - this.y) * (next / this.z)
            this.z = next
            this.follow = false
            this.apply()
          }

          const full = (on) => {
            root.classList.toggle("map-full", on)
            if (on && root.requestFullscreen) root.requestFullscreen().catch(() => {})
            if (!on && document.fullscreenElement) document.exitFullscreen()
            this.follow = true
            requestAnimationFrame(this.fit)
          }
          const acts = {
            in: () => zoom(this.z * 1.2, el.clientWidth / 2, el.clientHeight / 2),
            out: () => zoom(this.z / 1.2, el.clientWidth / 2, el.clientHeight / 2),
            fit: () => { this.follow = true; this.fit() },
            full: () => full(!root.classList.contains("map-full")),
            reset: () => {
              localStorage.removeItem(key())
              this.place()
              acts.fit()
            }
          }
          el.addEventListener("click", (e) => {
            const button = e.target.closest("[data-map-act]")
            if (button) acts[button.dataset.mapAct]()
          })

          // Pointing at a line lights it and the two cards it joins, and fades the rest.
          const light = (line) => {
            el.querySelectorAll(".lit").forEach((n) => n.classList.remove("lit"))
            el.classList.toggle("map-hover", !!line)
            if (!line) return
            line.classList.add("lit")
            for (const agent of [line.dataset.from, line.dataset.to]) {
              el.querySelector(`button[phx-value-agent="${CSS.escape(agent)}"]`)?.classList.add("lit")
            }
          }
          // A clicked line stays lit until a click anywhere else; the zoom buttons do not count.
          const id = (line) => [line.dataset.from, line.dataset.to, line.dataset.kind].join(" ")
          const pinnedLine = () => [...el.querySelectorAll("[data-line]")].find((l) => id(l) === this.pinned)
          this.relight = () => light(this.pinned ? pinnedLine() : null)
          this.onPick = (e) => {
            if (e.target.closest("[data-map-controls]")) return
            const line = e.target.closest("#map-canvas [data-line]")
            if (!line && !this.pinned) return
            this.pinned = line && id(line) !== this.pinned ? id(line) : null
            this.relight()
          }
          document.addEventListener("click", this.onPick)
          el.addEventListener("pointerover", (e) => { if (!this.pinned) light(e.target.closest("[data-line]")) })
          el.addEventListener("pointerleave", () => { if (!this.pinned) light(null) })

          let drag = null
          el.addEventListener("pointerdown", (e) => {
            if (e.button !== 0 || e.target.closest("[data-map-controls]")) return
            const card = e.target.closest("[data-card]")
            const from = card ? {x: card.offsetLeft, y: card.offsetTop} : {x: this.x, y: this.y}
            drag = {card, px: e.clientX, py: e.clientY, ...from, moved: false}
          })
          el.addEventListener("pointermove", (e) => {
            if (!drag) return
            const dx = e.clientX - drag.px, dy = e.clientY - drag.py
            if (!drag.moved && Math.hypot(dx, dy) < 4) return
            // Capturing only once it is a drag leaves a plain click on a card alone.
            if (!drag.moved) { drag.moved = true; el.setPointerCapture(e.pointerId); el.style.cursor = "grabbing" }
            this.follow = false
            if (drag.card) {
              const spot = {x: Math.round(drag.x + dx / this.z), y: Math.round(drag.y + dy / this.z)}
              drag.positions = {...saved(), [name(drag.card)]: spot}
              this.place(drag.positions)
            } else {
              this.x = drag.x + dx; this.y = drag.y + dy
              this.apply()
            }
          })
          const release = () => {
            if (drag && drag.moved) {
              const swallow = (e) => { e.stopPropagation(); e.preventDefault() }
              el.addEventListener("click", swallow, {capture: true, once: true})
              setTimeout(() => el.removeEventListener("click", swallow, true), 0)
              // A browser that refuses storage keeps the arrangement until the next patch.
              if (drag.positions) try { localStorage.setItem(key(), JSON.stringify(drag.positions)) } catch (_e) {}
            }
            drag = null
            el.style.cursor = ""
          }
          el.addEventListener("pointerup", release)
          el.addEventListener("pointercancel", release)

          el.addEventListener("wheel", (e) => {
            const key = e.ctrlKey || e.metaKey || e.shiftKey
            if (!key && !root.classList.contains("map-full")) return
            e.preventDefault()
            if (key) {
              const r = el.getBoundingClientRect()
              zoom(this.z * Math.exp(-(e.deltaY || e.deltaX) * 0.002), e.clientX - r.left, e.clientY - r.top)
            } else {
              this.x -= e.deltaX; this.y -= e.deltaY
              this.follow = false
              this.apply()
            }
          }, {passive: false})

          // Leaving full screen with Esc goes through the browser, not our button.
          this.onFull = () => { if (!document.fullscreenElement && root.classList.contains("map-full")) full(false) }
          document.addEventListener("fullscreenchange", this.onFull)
          this.resize = new ResizeObserver(() => { if (this.follow) this.fit() })
          this.resize.observe(el)
          this.place()
          this.fit()
        },
        // A patch puts back the server's styles, so ours are written again.
        updated() {
          this.place()
          this.relight()
          this.follow ? this.fit() : this.apply()
        },
        destroyed() {
          this.resize.disconnect()
          document.removeEventListener("fullscreenchange", this.onFull)
          document.removeEventListener("click", this.onPick)
          root.classList.remove("map-full")
          if (document.fullscreenElement) document.exitFullscreen()
        }
      }
    </script>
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
      data-card
      data-x={@card.x}
      data-y={@card.y}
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
