defmodule PepeWeb.TracesLive do
  @moduledoc """
  Traces section: a durable record of recent agent runs across every surface. The list
  shows each run's outcome, timing and the tools it called; opening one replays the whole
  run step by step (the prompt, each tool call with its arguments and result, failovers,
  token usage and the final reply) so you can see exactly what an agent did.

  Read-only over `Pepe.Trace`; nothing here re-executes a run.
  """
  use PepeWeb, :live_view
  use Gettext, backend: Pepe.Gettext

  import PepeWeb.DashUI
  import PepeWeb.DashData

  alias Pepe.Agent.SessionTitles
  alias Pepe.Config
  alias Pepe.Pricing
  alias Pepe.Trace
  alias Pepe.Usage

  @per_page 25
  @cap 1000

  # How often a page with a run in progress looks again (milliseconds).
  @refresh_ms 3_000

  @impl true
  def mount(params, _session, socket) do
    if connected?(socket), do: Process.send_after(self(), :refresh, @refresh_ms)

    {:ok,
     socket
     |> assign(
       page_title: "Pepe: Traces",
       scope: params["scope"] || "all",
       projects: Config.project_slugs(),
       new_project: false,
       selected: nil,
       selected_scope: nil,
       selected_recorded: false,
       f_agent: "",
       f_source: "",
       f_outcome: "",
       f_from: "",
       f_to: "",
       page: 1,
       group_by_session: false,
       expanded_group: nil
     )
     |> load_list()}
  end

  # Pull the raw traces once; filtering and paging happen in memory over this list.
  defp load_list(socket) do
    scope = socket.assigns.scope
    scopes = if scope == "all", do: Trace.scopes(), else: [scope]

    traces =
      scopes
      |> Enum.flat_map(fn s -> Enum.map(Trace.recent(s, @cap), &Map.put(&1, "scope", s)) end)
      |> Enum.sort_by(& &1["at"], :desc)
      |> Enum.take(@cap)

    socket
    |> assign(
      all_traces: traces,
      agents: agent_options(traces),
      sources: source_options(traces),
      prices: prices(traces)
    )
    |> apply_view()
  end

  # Total {input, output} tokens across a run's model calls.
  defp run_tokens(t) do
    Enum.reduce(t["usage"] || [], {0, 0}, fn u, {i, o} -> {i + (u["in"] || 0), o + (u["out"] || 0)} end)
  end

  # Each model's price, looked up once: a lookup scans the whole price book, so doing it per
  # model call took seconds to draw one page.
  defp prices(traces) do
    models = Config.models() |> Map.new(&{&1.name, &1})
    cache = Pricing.load_cache()

    for t <- traces, u <- t["usage"] || [], uniq: true, into: %{} do
      {u["model"], Usage.price_for(u["model"], models, cache)}
    end
  end

  # Provider cost of a run, summing each model call at its price (missing price -> 0).
  defp run_cost(t, prices) do
    Enum.reduce(t["usage"] || [], 0.0, fn u, acc ->
      {ip, op, cp} = Map.get(prices, u["model"], {nil, nil, nil})
      acc + Pricing.cost(u["in"] || 0, u["out"] || 0, u["cached"] || 0, ip, op, cp)
    end)
  end

  # Recompute the filtered slice and paging metadata from the current filters + page.
  # Grouped mode paginates over sessions instead of individual runs; either way the paging
  # assigns (@total/@pages/@page_from/@page_to) mean "how many of what's on screen".
  defp apply_view(socket) do
    a = socket.assigns
    filtered = filter_traces(a.all_traces, a.f_agent, a.f_source, a.f_outcome, a.f_from, a.f_to)

    if a.group_by_session,
      do: apply_grouped_view(socket, filtered),
      else: apply_flat_view(socket, filtered)
  end

  defp apply_flat_view(socket, filtered) do
    total = length(filtered)
    pages = max(1, ceil(total / @per_page))
    page = socket.assigns.page |> min(pages) |> max(1)

    assign(socket,
      total: total,
      pages: pages,
      page: page,
      page_from: (total == 0 && 0) || (page - 1) * @per_page + 1,
      page_to: min(page * @per_page, total),
      traces: Enum.slice(filtered, (page - 1) * @per_page, @per_page),
      session_groups: []
    )
  end

  defp apply_grouped_view(socket, filtered) do
    a = socket.assigns
    groups = session_groups(filtered, a.prices)
    total = length(groups)
    pages = max(1, ceil(total / @per_page))
    page = a.page |> min(pages) |> max(1)

    assign(socket,
      total: total,
      pages: pages,
      page: page,
      page_from: (total == 0 && 0) || (page - 1) * @per_page + 1,
      page_to: min(page * @per_page, total),
      # Titles only for what is on screen: each lookup reads the titles file.
      session_groups: groups |> Enum.slice((page - 1) * @per_page, @per_page) |> Enum.map(&%{&1 | title: SessionTitles.get(&1.id)}),
      traces: []
    )
  end

  # One conversation's runs, aggregated: total cost/tokens across every call in the session, so
  # "how much did this conversation cost" doesn't require adding up rows by hand. Runs with no
  # session (older traces, one-shot calls) aren't conversations, so each stays its own group
  # rather than getting lumped into a misleading catch-all bucket.
  defp session_groups(traces, prices) do
    traces
    |> Enum.group_by(&group_key/1)
    |> Enum.map(fn {key, ts} -> build_group(key, ts, prices) end)
    |> Enum.sort_by(& &1.last_at, :desc)
  end

  defp group_key(t) do
    case t["session"] do
      s when is_binary(s) and s != "" -> s
      _ -> "solo:" <> to_string(t["id"])
    end
  end

  defp build_group(key, ts, prices) do
    sorted = Enum.sort_by(ts, & &1["at"], :desc)
    last = List.first(sorted)
    first = List.last(sorted)

    {tin, tout} =
      Enum.reduce(ts, {0, 0}, fn t, {i, o} ->
        {ti, to} = run_tokens(t)
        {i + ti, o + to}
      end)

    %{
      id: key,
      title: nil,
      count: length(ts),
      agents: ts |> Enum.map(& &1["agent"]) |> Enum.reject(&(&1 in [nil, ""])) |> Enum.uniq(),
      source: trace_source(last),
      last_at: last["at"],
      first_at: first["at"],
      tokens_in: tin,
      tokens_out: tout,
      cost: Enum.reduce(ts, 0.0, &(run_cost(&1, prices) + &2)),
      traces: sorted
    }
  end

  defp filter_traces(traces, agent, source, outcome, from, to) do
    from_unix = day_start(from)
    to_unix = day_end(to)

    Enum.filter(traces, &trace_matches?(&1, agent, source, outcome, from_unix, to_unix))
  end

  defp trace_matches?(t, agent, source, outcome, from_unix, to_unix) do
    (agent == "" or t["agent"] == agent) and
      (source == "" or trace_source(t) == source) and
      outcome_matches?(t["outcome"], outcome) and
      within?(t["at"], from_unix, to_unix)
  end

  defp within?(at, from_unix, to_unix) do
    (is_nil(from_unix) or (is_integer(at) and at >= from_unix)) and
      (is_nil(to_unix) or (is_integer(at) and at <= to_unix))
  end

  # The trigger of a run: an explicit source, or derived from the session key (older traces).
  defp trace_source(t), do: t["source"] || Trace.source_from_session(t["session"])

  defp outcome_matches?(_o, ""), do: true
  defp outcome_matches?(o, kind) when is_map(o), do: o["kind"] == kind
  defp outcome_matches?(_o, _kind), do: false

  # The internal error captured on a failed run (`outcome.reason`), so it can be shown in the trace
  # instead of just an "error" badge - the operator can diagnose from the dashboard, no server logs.
  defp error_reason(%{"outcome" => %{"kind" => "error", "reason" => reason}})
       when is_binary(reason) and reason != "",
       do: reason

  defp error_reason(_trace), do: nil

  defp agent_options(traces) do
    traces |> Enum.map(& &1["agent"]) |> Enum.reject(&(&1 in [nil, ""])) |> Enum.uniq() |> Enum.sort()
  end

  defp source_options(traces) do
    traces |> Enum.map(&trace_source/1) |> Enum.reject(&(&1 in [nil, ""])) |> Enum.uniq() |> Enum.sort()
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.flash_group flash={@flash} />
    <div class={shell_cls()}>
      <.sidebar active="traces" scope={@scope} projects={@projects} new_project={@new_project} />
      <main class="flex min-w-0 flex-1 flex-col">
        <.view_header active="traces"
          icon="🧵"
          title={(@selected && gettext("Trace")) || gettext("Traces")}
          desc={
            (@selected && gettext("Step-by-step replay of one task.")) ||
              gettext("Recent tasks from every channel, with the result, how long each took and which tools it used. Open one to replay it step by step.")
          }
        >
          <%!-- Your traces are the test data you already have. When a run went right, this is
                where you say so, and it becomes a case that has to keep going right. --%>
          <span :if={@selected && !@selected_recorded} class="max-w-[14rem] text-xs leading-snug text-zinc-500">
            {gettext("saves this task as a future check")}
          </span>
          <button :if={@selected && !@selected_recorded} phx-click="promote" class={btn()}
            data-confirm={gettext("Keep this run as an eval case? It will assert that the agent still calls the same tools for this prompt.")}>
            {gettext("✓ This went right")}
          </button>
          <%!-- Same padding/height as btn_ghost() so replacing the button on save doesn't
                reflow the action row. --%>
          <span :if={@selected && @selected_recorded}
            class="inline-flex items-center rounded-lg border border-zinc-800 bg-zinc-800 px-3.5 py-2 text-sm text-zinc-400"
            title={gettext("Saved to the \"recorded\" test group. From now on it is checked whenever you run your tests.")}>
            {gettext("✓ Saved as a test case")}
          </span>
          <button :if={@selected} phx-click="close" class={btn_ghost()}>{gettext("← Back")}</button>
          <button :if={!@selected} phx-click="toggle_grouping" class={btn_ghost()}>
            {(@group_by_session && gettext("Flat list")) || gettext("Group by conversation")}
          </button>
          <button :if={!@selected} phx-click="refresh" class={btn_ghost()}>{gettext("Refresh")}</button>
        </.view_header>

        <div class="flex min-h-0 flex-1 flex-col">
          <.filter_bar
            :if={!@selected}
            agents={@agents}
            sources={@sources}
            f_agent={@f_agent}
            f_source={@f_source}
            f_outcome={@f_outcome}
            f_from={@f_from}
            f_to={@f_to}
          />
          <%!-- A new id per page makes it a new scroll box, so turning a page starts at the top. --%>
          <div id={"traces-page-#{@page}"} class="page-body flex-1 overflow-y-auto px-4 pb-8 pt-1 sm:px-8 xl:px-14">
            <.trace_list :if={!@selected and !@group_by_session} traces={@traces} total={@total} prices={@prices} />
            <.session_list
              :if={!@selected and @group_by_session}
              groups={@session_groups}
              total={@total}
              expanded={@expanded_group}
              prices={@prices}
            />
            <.detail :if={@selected} trace={@selected} prices={@prices} />
          </div>
          <.pager
            :if={!@selected and @total > 0}
            page={@page}
            pages={@pages}
            from={@page_from}
            to={@page_to}
            total={@total}
          />
        </div>
      </main>
    </div>
    """
  end

  attr :agents, :list, required: true
  attr :sources, :list, required: true
  attr :f_agent, :string, required: true
  attr :f_source, :string, required: true
  attr :f_outcome, :string, required: true
  attr :f_from, :string, required: true
  attr :f_to, :string, required: true

  defp filter_bar(assigns) do
    ~H"""
    <form id="trace-filters" phx-change="filter" class="flex flex-wrap items-end gap-3 border-b border-zinc-800 px-4 py-3 sm:px-8 xl:px-14">
      <div>
        <label class="mb-1 block text-xs font-medium text-zinc-500">{gettext("Agent")}</label>
        <select name="agent" class={[fld(), "py-1.5"]}>
          <option value="">{gettext("All agents")}</option>
          <option :for={a <- @agents} value={a} selected={a == @f_agent}>{Pepe.Project.label(a)}</option>
        </select>
      </div>
      <div>
        <label class="mb-1 block text-xs font-medium text-zinc-500">{gettext("Source")}</label>
        <select name="source" class={[fld(), "py-1.5"]}>
          <option value="">{gettext("Any source")}</option>
          <option :for={s <- @sources} value={s} selected={s == @f_source}>{source_label(s)}</option>
        </select>
      </div>
      <div>
        <label class="mb-1 block text-xs font-medium text-zinc-500">{gettext("Outcome")}</label>
        <select name="outcome" class={[fld(), "py-1.5"]}>
          <option value="" selected={@f_outcome == ""}>{gettext("Any outcome")}</option>
          <option value="ok" selected={@f_outcome == "ok"}>{gettext("Ok")}</option>
          <option value="error" selected={@f_outcome == "error"}>{gettext("Error")}</option>
          <option value="running" selected={@f_outcome == "running"}>{gettext("In progress")}</option>
          <option value="interrupted" selected={@f_outcome == "interrupted"}>{gettext("Interrupted")}</option>
        </select>
      </div>
      <div>
        <label class="mb-1 block text-xs font-medium text-zinc-500">{gettext("From")}</label>
        <input type="date" name="from" value={@f_from} class={[fld(), "py-1.5"]} />
      </div>
      <div>
        <label class="mb-1 block text-xs font-medium text-zinc-500">{gettext("Until")}</label>
        <input type="date" name="to" value={@f_to} class={[fld(), "py-1.5"]} />
      </div>
      <%!-- Same wrapper shape as a field (an aria-hidden label spacer of the same height,
            then the control), so the button lines up with the inputs on its own rather
            than through a hand-tuned offset that only holds for the current field height. --%>
      <div :if={@f_agent != "" or @f_source != "" or @f_outcome != "" or @f_from != "" or @f_to != ""}>
        <span aria-hidden="true" class="mb-1 block text-xs font-medium">&nbsp;</span>
        <button type="button" phx-click="clear_filters" class={btn_ghost()}>
          {gettext("Clear")}
        </button>
      </div>
    </form>
    """
  end

  attr :page, :integer, required: true
  attr :pages, :integer, required: true
  attr :from, :integer, required: true
  attr :to, :integer, required: true
  attr :total, :integer, required: true

  defp pager(assigns) do
    ~H"""
    <div class="flex items-center justify-between border-t border-zinc-800 px-4 py-3 text-sm text-zinc-500 sm:px-8 xl:px-14">
      <span>{gettext("%{from}-%{to} of %{total}", from: @from, to: @to, total: @total)}</span>
      <div class="flex items-center gap-2">
        <button phx-click="page" phx-value-page={@page - 1} disabled={@page <= 1} class={[btn_ghost(), @page <= 1 && "opacity-40"]}>
          {gettext("← Previous")}
        </button>
        <span class="tabular-nums text-zinc-400">{@page} / {@pages}</span>
        <button phx-click="page" phx-value-page={@page + 1} disabled={@page >= @pages} class={[btn_ghost(), @page >= @pages && "opacity-40"]}>
          {gettext("Next →")}
        </button>
      </div>
    </div>
    """
  end

  attr :traces, :list, required: true
  attr :total, :integer, required: true
  attr :prices, :map, required: true
  # Rendered inside another card (a session group's expanded body), which already draws the
  # border and rounding - drawing our own too gives a double border with dead space between.
  attr :nested, :boolean, default: false

  defp trace_list(assigns) do
    ~H"""
    <div
      :if={@total == 0}
      class={["p-10 text-center text-zinc-500", !@nested && "rounded-xl border border-dashed border-zinc-800"]}
    >
      {gettext("No tasks match these filters. Every task an agent does shows up here.")}
    </div>
    <div :if={@traces != []} class={["overflow-x-auto", !@nested && "rounded-[14px] border border-zinc-800"]}>
      <table class="w-full min-w-[720px] text-[14px]">
        <thead class="border-b border-zinc-800 text-left">
          <tr>
            <th class={[th(), "px-3 py-3"]}>{gettext("When")}</th>
            <th class={[th(), "px-3 py-3"]}>{gettext("Agent")}</th>
            <th class={[th(), "px-3 py-3"]}>{gettext("Source")}</th>
            <th class={[th(), "px-3 py-3"]}>{gettext("Request")}</th>
            <th class={[th(), "px-3 py-3"]}>{gettext("Outcome")}</th>
            <th class={[th(), "px-3 py-3"]}>{gettext("Tools")}</th>
            <th class={[th(), "px-3 py-3 text-right"]}>{gettext("Cost")}</th>
            <th class="px-3 py-3"></th>
          </tr>
        </thead>
        <tbody>
          <tr :for={t <- @traces} class="border-t border-zinc-800 transition hover:bg-white/[.03]">
            <td class="whitespace-nowrap px-3 py-2 font-mono text-sm text-zinc-400">{fmt_at(t["at"])}</td>
            <td class="px-3 py-2">
              <span class="text-zinc-200">{Pepe.Project.label(t["agent"])}</span>
            </td>
            <td class="whitespace-nowrap px-3 py-2">
              <span class={tag(:muted)}>{source_label(trace_source(t))}</span>
            </td>
            <td class="px-3 py-2 text-sm text-zinc-400">
              <div class="max-w-[15rem] truncate">{prompt_snippet(t["prompt"])}</div>
            </td>
            <td class="px-3 py-2"><.outcome_badge outcome={t["outcome"]} /></td>
            <td class="px-3 py-2 text-sm text-zinc-400">{tools_label(t["tools"])}</td>
            <td class="whitespace-nowrap px-3 py-2 text-right">
              <% {ti, to} = run_tokens(t) %>
              <% cost = run_cost(t, @prices) %>
              <div :if={cost > 0} class="text-sm text-zinc-300" title={gettext("Estimated provider cost of this task, based on its usage.")}>
                {fmt_cost(cost)}
              </div>
              <div
                :if={ti + to > 0}
                class="text-xs text-zinc-600"
                title={gettext("Input tokens → output tokens (%{in} in, %{out} out).", in: ti, out: to)}
              >
                {fmt_tokens(ti)} → {fmt_tokens(to)}
              </div>
              <span :if={ti + to == 0} class="text-sm text-zinc-600" title={gettext("No usage was recorded for this task.")}>–</span>
            </td>
            <td class="px-3 py-2 text-right">
              <button phx-click="open" phx-value-scope={t["scope"]} phx-value-id={t["id"]} class={btn_ghost()}>
                {gettext("Replay")}
              </button>
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  attr :groups, :list, required: true
  attr :total, :integer, required: true
  attr :expanded, :string, default: nil
  attr :prices, :map, required: true

  defp session_list(assigns) do
    ~H"""
    <div :if={@total == 0} class="rounded-xl border border-dashed border-zinc-800 p-10 text-center text-zinc-500">
      {gettext("No tasks match these filters.")}
    </div>
    <div :if={@groups != []} class="space-y-2">
      <div :for={g <- @groups} class="overflow-hidden rounded-xl border border-zinc-800">
        <button
          type="button"
          phx-click="toggle_group"
          phx-value-key={g.id}
          class="flex w-full flex-wrap items-center justify-between gap-3 bg-zinc-900/40 px-4 py-3 text-left hover:bg-zinc-900/70"
        >
          <div class="min-w-0">
            <div class="truncate text-base font-medium text-zinc-100">{g.title || g.id}</div>
            <div class="mt-0.5 truncate text-xs text-zinc-500">
              {g.id}, {gettext("%{n} runs", n: g.count)}, {Enum.join(g.agents, ", ")}
              <span :if={g.source}>{source_label(g.source)}</span>
            </div>
          </div>
          <div class="flex shrink-0 items-center gap-4 text-right">
            <div :if={g.cost > 0} class="text-sm text-zinc-300" title={gettext("Total estimated cost of all tasks in this conversation.")}>
              {fmt_cost(g.cost)}
            </div>
            <div :if={g.tokens_in + g.tokens_out > 0} class="text-xs text-zinc-600">
              {fmt_tokens(g.tokens_in)} → {fmt_tokens(g.tokens_out)}
            </div>
            <div class="whitespace-nowrap font-mono text-xs text-zinc-500">{fmt_at(g.last_at)}</div>
          </div>
        </button>
        <div :if={@expanded == g.id} class="border-t border-zinc-800">
          <.trace_list traces={g.traces} total={length(g.traces)} prices={@prices} nested />
        </div>
      </div>
    </div>
    """
  end

  attr :trace, :map, required: true
  attr :prices, :map, required: true

  defp detail(assigns) do
    {tin, tout} = run_tokens(assigns.trace)
    events = assigns.trace["events"] || []

    assigns =
      assign(assigns,
        tokens_in: tin,
        tokens_out: tout,
        cost: run_cost(assigns.trace, assigns.prices),
        run: Enum.find(events, &(&1["t"] == "run")),
        events: Enum.reject(events, &(&1["t"] == "run"))
      )

    ~H"""
    <div class="max-w-3xl space-y-5">
      <div class={card()}>
        <div class="flex flex-wrap items-center justify-between gap-3">
          <div>
            <div class="text-lg font-semibold">{Pepe.Project.label(@trace["agent"])}</div>
            <div class="mt-0.5 text-sm text-zinc-500">
              {fmt_at(@trace["at"])}, {fmt_ms(@trace["ms"])}
              <span class="ml-1">{source_label(trace_source(@trace))}</span>
            </div>
          </div>
          <.outcome_badge outcome={@trace["outcome"]} />
        </div>

        <.meta_list class="mt-4">
          <:item label={gettext("Agent")}>{Pepe.Project.in_sentence(@trace["agent"])}</:item>
          <:item label={gettext("Channel")}>{source_label(trace_source(@trace))}</:item>
          <:item :if={chat_line(@trace)} label={gettext("Chat")}>{chat_line(@trace)}</:item>
          <:item :if={@run && @run["sender"]} label={gettext("Person")}>{@run["sender"]}</:item>
          <:item :if={@trace["session"]} label={gettext("Conversation")} mono>{@trace["session"]}</:item>
          <:item :if={@run && @run["model"]} label={gettext("Model")} mono>{model_line(@run)}</:item>
          <:item :if={@run && @run["host"]} label={gettext("Provider")} mono>{@run["host"]}</:item>
          <:item :if={@run && (@run["fallbacks"] || []) != []} label={gettext("Fallbacks")} mono>{Enum.join(@run["fallbacks"], ", ")}</:item>
          <:item :if={@run && is_integer(@run["tools"])} label={gettext("Tools")} mono>{@run["tools"]}</:item>
        </.meta_list>
        <.meta_list :if={@tokens_in + @tokens_out > 0} class="mt-4">
          <:item label={gettext("Input")} mono>{@tokens_in} {gettext("tokens")}</:item>
          <:item label={gettext("Output")} mono>{@tokens_out} {gettext("tokens")}</:item>
          <:item label={gettext("Cost")} mono>{fmt_cost(@cost)}</:item>
        </.meta_list>
        <div :if={@trace["prompt"]} class="mt-3 rounded-lg bg-zinc-950/60 p-3">
          <div class="mb-1 font-mono text-[11px] font-normal uppercase tracking-[.18em] text-zinc-600">{gettext("Instructions")}</div>
          <div class="whitespace-pre-wrap break-words text-base text-zinc-300">{@trace["prompt"]}</div>
        </div>
        <.notice :if={error_reason(@trace)} kind={:danger} label={gettext("Error detail")} class="mt-4">
          <pre class="overflow-x-auto whitespace-pre-wrap break-words font-mono text-[13.5px] leading-relaxed text-zinc-200">{error_reason(@trace)}</pre>
        </.notice>
      </div>

      <ol class="relative space-y-3 border-l border-zinc-800 pl-5">
        <li :for={ev <- @events} class="relative">
          <span class="absolute -left-[26px] top-1 flex h-5 w-5 items-center justify-center rounded-full bg-zinc-900 text-xs ring-1 ring-zinc-700">
            <.icon name={event_icon(ev)} class="size-3 text-zinc-400" />
          </span>
          <.event ev={ev} />
        </li>
        <li :if={@events == []} class="text-sm text-zinc-500">{gettext("This task ended before doing anything.")}</li>
      </ol>
    </div>
    """
  end

  attr :ev, :map, required: true

  defp event(%{ev: %{"t" => "tool_call"}} = assigns) do
    ~H"""
    <div>
      <div class="text-base font-medium text-orange-300">{gettext("Tool")}, {@ev["name"]}</div>
      <.blob text={@ev["args"]} />
    </div>
    """
  end

  defp event(%{ev: %{"t" => "tool_result"}} = assigns) do
    ~H"""
    <div>
      <div class="text-sm text-zinc-500">{gettext("Result")}, {@ev["name"]}</div>
      <.blob text={@ev["out"]} />
    </div>
    """
  end

  defp event(%{ev: %{"t" => "assistant"}} = assigns) do
    ~H"""
    <div>
      <div class="text-sm text-zinc-500">{gettext("Assistant")}</div>
      <div class="mt-1 whitespace-pre-wrap break-words text-base text-zinc-200">{@ev["text"]}</div>
    </div>
    """
  end

  defp event(%{ev: %{"t" => "tool_denied"}} = assigns) do
    ~H"""
    <div class="text-base text-yellow-400">
      {gettext("Blocked")}, {@ev["name"]}
      <span :if={@ev["reason"]} class="text-zinc-400">- {@ev["reason"]}</span>
    </div>
    """
  end

  defp event(%{ev: %{"t" => "failover"}} = assigns) do
    ~H"""
    <div class="text-sm text-zinc-400">{gettext("Failover")}: {@ev["from"]} → {@ev["to"]}</div>
    """
  end

  defp event(%{ev: %{"t" => "triage"}} = assigns) do
    ~H"""
    <div class="text-sm text-zinc-400">
      {gettext("Message sorting")} ({@ev["triage_model"]}): {triage_verdict_label(@ev["verdict"])}
      <span :if={@ev["chosen_model"]}>→ {@ev["chosen_model"]}</span>
    </div>
    """
  end

  defp event(%{ev: %{"t" => "hook"}} = assigns) do
    ~H"""
    <div class="text-sm text-zinc-400">{gettext("Privacy rule")}, {@ev["name"]} ({stage_label(@ev["stage"])}): {hook_result_label(@ev)}</div>
    """
  end

  defp event(%{ev: %{"t" => "usage"}} = assigns) do
    ~H"""
    <div class="text-sm text-zinc-500">
      {@ev["model"]}, {gettext("in")} {@ev["in"]}, {gettext("out")} {@ev["out"]} {gettext("tokens")}
    </div>
    """
  end

  defp event(%{ev: %{"t" => "error"}} = assigns) do
    ~H"""
    <div class="text-base text-red-400">{gettext("Error")}: {@ev["reason"]}</div>
    """
  end

  defp event(assigns), do: ~H""

  attr :text, :any, default: nil

  # A tool call's arguments or its result. Arguments arrive as raw JSON, so a call with more
  # than one key is unreadable on a single line - pretty-print whatever parses as JSON, and
  # leave anything else (plain tool output) exactly as it came. Height is capped with the
  # block's own scrollbar rather than truncated: this is the screen for reading a run step by
  # step, so a long result has to stay fully readable without burying the steps below it.
  defp blob(assigns) do
    ~H"""
    <pre class="mt-1 max-h-72 overflow-auto rounded-lg bg-zinc-950/70 p-2.5 text-xs leading-relaxed text-zinc-400"><code>{pretty(@text)}</code></pre>
    """
  end

  defp pretty(text) when is_binary(text) do
    case Jason.decode(text) do
      {:ok, data} when is_map(data) or is_list(data) -> Jason.encode!(data, pretty: true)
      _ -> text
    end
  end

  defp pretty(nil), do: ""
  defp pretty(other), do: inspect(other)

  defp triage_verdict_label("simple"), do: gettext("simple")
  defp triage_verdict_label("complex"), do: gettext("complex")
  defp triage_verdict_label("failed"), do: gettext("unavailable, skipped")
  defp triage_verdict_label(v), do: v

  # The point in the run a hook ran at (`Pepe.Hooks`): on the way in, on the way out, or on a
  # tool's raw output before it joins the conversation.
  defp stage_label("inbound"), do: gettext("inbound")
  defp stage_label("outbound"), do: gettext("outbound")
  defp stage_label("tool_result"), do: gettext("tool result")
  defp stage_label(other) when is_binary(other), do: other
  defp stage_label(_), do: "–"

  defp hook_result_label(%{"changed" => false}), do: gettext("no change")

  defp hook_result_label(%{"changed" => true, "entries" => n}) when is_integer(n) and n > 0,
    do: gettext("changed, %{n} can be undone", n: n)

  defp hook_result_label(%{"changed" => true}), do: gettext("changed")

  attr :outcome, :map, default: nil

  defp outcome_badge(%{outcome: %{"kind" => "error"} = o} = assigns) do
    assigns = assign(assigns, reason: o["reason"])

    ~H"""
    <span class="rounded-full bg-red-500/15 px-2.5 py-1 text-xs font-medium text-red-400" title={@reason}>{gettext("error")}</span>
    """
  end

  defp outcome_badge(%{outcome: %{"kind" => "ok"}} = assigns) do
    ~H"""
    <span class="rounded-full bg-teal-ink/15 px-2.5 py-1 text-xs font-medium text-teal-ink">{gettext("ok")}</span>
    """
  end

  defp outcome_badge(%{outcome: %{"kind" => "running"}} = assigns) do
    ~H"""
    <span class="inline-flex items-center gap-1.5 rounded-full bg-amber-500/15 px-2.5 py-1 text-xs font-medium text-amber-400">
      <span class="size-1.5 animate-pulse rounded-full bg-amber-400"></span>{gettext("in progress")}
    </span>
    """
  end

  defp outcome_badge(%{outcome: %{"kind" => "interrupted"}} = assigns) do
    ~H"""
    <span
      class="rounded-full bg-red-500/15 px-2.5 py-1 text-xs font-medium text-red-400"
      title={gettext("The run stopped before it finished, so its result was never recorded.")}
    >
      {gettext("interrupted")}
    </span>
    """
  end

  defp outcome_badge(assigns) do
    ~H"""
    <span class="rounded-full bg-zinc-700/40 px-2.5 py-1 text-xs text-zinc-400">–</span>
    """
  end

  # While any run is in progress, look again so it moves from "in progress" to its result
  # without a reload; with nothing running this is one cheap check.
  @impl true
  def handle_info(:refresh, socket) do
    Process.send_after(self(), :refresh, @refresh_ms)
    {:noreply, if(running?(socket), do: refresh_running(socket), else: socket)}
  end

  defp running?(%{assigns: a}) do
    Enum.any?(a.all_traces, &running_trace?/1) or running_trace?(a.selected)
  end

  defp running_trace?(%{"outcome" => %{"kind" => "running"}}), do: true
  defp running_trace?(_), do: false

  defp refresh_running(socket) do
    socket = load_list(socket)

    case socket.assigns do
      %{selected: %{"id" => id}, selected_scope: scope} -> assign(socket, selected: Trace.get(scope, id))
      _ -> socket
    end
  end

  @impl true
  def handle_event("open", %{"scope" => scope, "id" => id}, socket) do
    {:noreply,
     assign(socket,
       selected: Trace.get(scope, id),
       selected_scope: scope,
       selected_recorded: Pepe.Eval.FromTrace.already_case?("recorded", id)
     )}
  end

  # Promote the open trace into an eval case. The suite is "recorded" so everything captured
  # this way lands in one place and `mix pepe eval recorded` is the whole regression run.
  def handle_event("promote", _p, socket) do
    case Pepe.Eval.FromTrace.promote(socket.assigns.selected_scope, socket.assigns.selected["id"], "recorded") do
      {:ok, kase} ->
        tools = kase["expect"]["tool_called"] || []

        message =
          if tools == [],
            do: gettext("Kept. No tools were used, so the test checks that the agent still answers this without using any."),
            else: gettext("Kept. The test checks that the agent still uses %{tools} for this.", tools: Enum.join(tools, ", "))

        {:noreply, socket |> assign(selected_recorded: true) |> put_flash(:info, message)}

      {:error, :already_recorded} ->
        {:noreply,
         socket
         |> assign(selected_recorded: true)
         |> put_flash(:error, gettext("This run is already saved as an eval case."))}

      {:error, why} ->
        {:noreply, put_flash(socket, :error, to_string(why))}
    end
  end

  def handle_event("close", _p, socket), do: {:noreply, assign(socket, selected: nil)}

  def handle_event("refresh", _p, socket), do: {:noreply, load_list(socket)}

  def handle_event("toggle_grouping", _p, socket) do
    {:noreply,
     socket
     |> assign(group_by_session: !socket.assigns.group_by_session, expanded_group: nil, page: 1)
     |> apply_view()}
  end

  def handle_event("toggle_group", %{"key" => key}, socket) do
    expanded = if socket.assigns.expanded_group == key, do: nil, else: key
    {:noreply, assign(socket, expanded_group: expanded)}
  end

  def handle_event("filter", params, socket) do
    {:noreply,
     socket
     |> assign(
       f_agent: params["agent"] || "",
       f_source: params["source"] || "",
       f_outcome: params["outcome"] || "",
       f_from: params["from"] || "",
       f_to: params["to"] || "",
       page: 1
     )
     |> apply_view()}
  end

  def handle_event("clear_filters", _p, socket) do
    {:noreply,
     socket
     |> assign(f_agent: "", f_source: "", f_outcome: "", f_from: "", f_to: "", page: 1)
     |> apply_view()}
  end

  def handle_event("page", %{"page" => page}, socket) do
    # Client-sent; parse leniently so a bad value can't crash the LiveView. `apply_view` clamps
    # the page into range.
    case Integer.parse(to_string(page)) do
      {page, ""} -> {:noreply, socket |> assign(page: page) |> apply_view()}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("set_scope", params, socket),
    do: {:noreply, set_scope(socket, params, "/traces")}

  def handle_event("toggle_new_project", _p, socket),
    do: {:noreply, assign(socket, new_project: !socket.assigns.new_project)}

  def handle_event("project_add", params, socket), do: {:noreply, add_project(socket, params)}

  # --- formatting helpers ------------------------------------------------------------

  # Where inside the channel it happened: a Telegram key reads as "bot: chat" by the names the
  # operator gave them (a topic suffix is dropped for the lookup, then put back). `nil` when
  # the key says nothing a person would read any better than the raw conversation row.
  defp chat_line(%{"session" => "telegram:" <> _ = key}) do
    {base, topic} =
      case String.split(key, "#", parts: 2) do
        [base, topic] -> {base, " (#" <> topic <> ")"}
        [base] -> {base, ""}
      end

    case Pepe.Labels.session(base) do
      ^base -> nil
      text -> text <> topic
    end
  end

  defp chat_line(_trace), do: nil

  defp model_line(%{"model" => name, "model_id" => id}) when is_binary(id) and id != name, do: "#{name} (#{id})"
  defp model_line(%{"model" => name}), do: name

  defp source_label("cron"), do: gettext("Schedule")
  defp source_label("eval"), do: gettext("Eval")
  defp source_label("heartbeat"), do: gettext("Heartbeat")
  defp source_label("manual"), do: gettext("Manual")
  defp source_label("cli"), do: "CLI"
  defp source_label("api"), do: "API"
  defp source_label("telegram"), do: "Telegram"
  defp source_label(other) when is_binary(other), do: String.capitalize(other)
  defp source_label(_), do: gettext("Manual")

  defp prompt_snippet(p) when is_binary(p) do
    case String.trim(p) do
      "" -> "–"
      s -> s |> String.replace(~r/\s+/u, " ") |> String.slice(0, 80)
    end
  end

  defp prompt_snippet(_), do: "–"

  defp tools_label([]), do: "–"

  defp tools_label(names) when is_list(names) do
    names
    |> Enum.frequencies()
    |> Enum.map_join(", ", fn
      {n, 1} -> n
      {n, c} -> "#{n} ×#{c}"
    end)
  end

  defp tools_label(_), do: "–"

  defp fmt_tokens(n) when is_integer(n) and n >= 1000, do: "#{Float.round(n / 1000, 1)}k"
  defp fmt_tokens(n) when is_integer(n), do: Integer.to_string(n)
  defp fmt_tokens(_), do: "0"

  # The cost of a run, in the operator's configured currency. `DashData.money/2` owns the
  # symbol and its spacing - the same formatter the Usage screen uses, so a run doesn't read
  # as "R$ 0.12" there and "US$ 0.12" here. What it doesn't do is vary the precision, and a
  # single run often costs a fraction of a cent, which its fixed two decimals would round to
  # zero: so the number is re-rendered at the precision this screen needs and swapped into
  # `money/2`'s output, leaving the currency itself with one definition.
  defp fmt_cost(c) when is_number(c) and c > 0 do
    decimals =
      cond do
        c >= 1 -> 2
        c >= 0.01 -> 4
        true -> 6
      end

    String.replace_suffix(
      money(c, Config.currency()),
      :erlang.float_to_binary(c / 1, decimals: 2),
      :erlang.float_to_binary(c / 1, decimals: decimals)
    )
  end

  defp fmt_cost(_), do: "–"

  defp fmt_ms(ms) when is_integer(ms) and ms >= 1000, do: "#{Float.round(ms / 1000, 1)} s"
  defp fmt_ms(ms) when is_integer(ms), do: "#{ms} ms"
  defp fmt_ms(_), do: "–"

  defp fmt_at(at) when is_integer(at), do: local_datetime(at, "%Y-%m-%d %H:%M:%S")
  defp fmt_at(_), do: "–"

  defp day_start(date), do: day_bound(date, ~T[00:00:00])
  defp day_end(date), do: day_bound(date, ~T[23:59:59])

  defp day_bound("", _time), do: nil

  defp day_bound(date, time) do
    case Date.from_iso8601(date) do
      {:ok, d} -> d |> DateTime.new!(time, "Etc/UTC") |> DateTime.to_unix()
      _ -> nil
    end
  end

  defp event_icon(%{"t" => "tool_call"}), do: "hero-wrench"
  defp event_icon(%{"t" => "tool_result"}), do: "hero-arrow-turn-down-right"
  defp event_icon(%{"t" => "assistant"}), do: "hero-chat-bubble-left"
  defp event_icon(%{"t" => "tool_denied"}), do: "hero-no-symbol"
  defp event_icon(%{"t" => "failover"}), do: "hero-arrows-right-left"
  defp event_icon(%{"t" => "triage"}), do: "hero-map"
  defp event_icon(%{"t" => "hook"}), do: "hero-shield-check"
  defp event_icon(%{"t" => "usage"}), do: "hero-clock"
  defp event_icon(%{"t" => "error"}), do: "hero-exclamation-triangle"
  defp event_icon(_), do: "hero-minus-small"
end
