defmodule PepeWeb.UsageLive do
  @moduledoc """
  Usage (billing) section: token consumption metered per project, agent and model,
  aggregated into billing cycles (hour / day / week / month / year). Shows provider
  cost and - when a project has a markup - the amount to bill, side by side. Prices
  come from the layered price book; a button refreshes the live cache.
  """
  use PepeWeb, :live_view
  use Gettext, backend: Pepe.Gettext

  import PepeWeb.DashUI
  import PepeWeb.DashData

  alias Pepe.Config
  alias Pepe.Pricing
  alias Pepe.Usage.Log
  alias Pepe.Usage.Runs

  @runs_shown 25

  @granularities %{
    "hour" => :hour,
    "day" => :day,
    "week" => :week,
    "month" => :month,
    "year" => :year
  }

  @impl true
  def mount(params, _session, socket) do
    {:ok,
     socket
     |> assign(
       page_title: "Pepe: Usage",
       scope: params["scope"] || "all",
       projects: Config.project_slugs(),
       new_project: false,
       granularity: "day",
       refreshing: false,
       cache_info: Pricing.cache_info()
     )
     |> assign(open_run: nil)
     |> load_summary()
     |> load_runs()}
  end

  defp load_summary(socket) do
    gran = Map.get(@granularities, socket.assigns.granularity, :day)
    assign(socket, summary: Pepe.Usage.summary(scope_arg(socket), gran, tz: Config.default_timezone()))
  end

  # The last messages, each with the several model calls it actually took. A cycle report
  # counts calls and so can never show this: what makes one message expensive is its number
  # of iterations, because each one re-sends a context the previous tool result just grew.
  defp load_runs(socket) do
    scope = scope_arg(socket)
    runs = Runs.list(scope, limit: @runs_shown)

    assign(socket, runs: runs, run_money: run_money(scope, runs))
  end

  defp run_money(scope, runs) do
    scope
    |> Log.entries_for_runs(Enum.map(runs, & &1["id"]))
    |> Pepe.Usage.price_entries()
    |> Enum.group_by(& &1["run_id"])
    |> Map.new(fn {run_id, entries} -> {run_id, sum_priced(entries)} end)
  end

  defp sum_priced(entries) do
    Enum.reduce(entries, %{calls: 0, total: 0, cost: 0.0, billable: 0.0}, fn e, acc ->
      %{
        calls: acc.calls + 1,
        total: acc.total + e["in"] + e["out"],
        cost: acc.cost + e["cost"],
        billable: acc.billable + e["billable"]
      }
    end)
  end

  defp scope_arg(socket), do: if(socket.assigns.scope == "all", do: :all, else: socket.assigns.scope)

  # "62% of input, saved $0.04": how much of the input the cache served and what that took off the bill.
  defp cache_sub(%{cached: cached, in: input, saved: saved}, currency) when cached > 0 and input > 0 do
    pct = round(cached * 100 / input)

    if saved > 0,
      do: gettext("%{pct}% of input, saved %{saved}", pct: pct, saved: money(saved, currency)),
      else: gettext("%{pct}% of input", pct: pct)
  end

  defp cache_sub(_totals, _currency), do: gettext("Nothing reused from cache yet")

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.flash_group flash={@flash} />
    <div class={shell_cls()}>
      <.sidebar active="usage" scope={@scope} projects={@projects} new_project={@new_project} />
      <main class="flex min-w-0 flex-1 flex-col">
        <.view_header active="usage"
          icon="📊"
          title={gettext("Usage & billing")}
          desc={gettext("How much each project, agent and model used, per billing period. Cost is what the provider charges; the amount to bill adds the project's markup. You can change each model's price.")}
        >
          <%!-- The freshness label is the whole reason to press the button, so it wraps under
                it on a phone instead of being hidden away at `sm:`. --%>
          <div class="flex flex-col items-start gap-1 sm:flex-row sm:items-center sm:gap-2">
            <div class="order-2 text-xs text-zinc-500 sm:order-1">{price_cache_label(@cache_info)}</div>
            <button
              phx-click="refresh_prices"
              disabled={@refreshing}
              class={[btn_ghost(), "order-1 sm:order-2"]}
              title={gettext("Gets the latest provider prices. Until then, the last saved prices are used.")}
            >
              {if @refreshing, do: gettext("Refreshing..."), else: gettext("Update prices")}
            </button>
          </div>
        </.view_header>

        <div class="page-body flex-1 space-y-5 overflow-y-auto px-4 pb-8 pt-1 sm:px-8 xl:px-14">
          <div class="flex flex-wrap items-center gap-2">
            <span class="text-sm text-zinc-500">{gettext("Cycle")}</span>
            <button :for={{g, label} <- granularity_options()} phx-click="set_granularity" phx-value-g={g}
              class={[
                "rounded-lg px-3 py-1.5 text-sm transition",
                (@granularity == g && "bg-orange-600 font-semibold text-on-accent") ||
                  "border border-zinc-800 bg-zinc-900 text-zinc-300 hover:border-zinc-700"
              ]}>{label}</button>
          </div>

          <div class="grid grid-cols-2 gap-3 sm:grid-cols-3 xl:grid-cols-5">
            <.stat label={gettext("Total tokens")} value={tokens(@summary.totals.total)}
              sub={gettext("%{in} in, %{out} out", in: tokens(@summary.totals.in), out: tokens(@summary.totals.out))} />
            <%!-- The part of the input the provider's prompt cache served again: billed at a
                  fraction of the normal price, which is why it gets its own figure. --%>
            <.stat label={gettext("From cache")} value={tokens(@summary.totals.cached)}
              sub={cache_sub(@summary.totals, @summary.currency)} />
            <.stat label={gettext("Calls")} value={Integer.to_string(@summary.totals.count)} />
            <%!-- What we paid. Tokens served by a subscription cost nothing here; the month's
                  flat fee is added on top, once, rather than pretending each token was bought. --%>
            <.stat label={gettext("Provider cost")}
              value={money(@summary.totals.cost + @summary.subscriptions, @summary.currency)}
              sub={
                @summary.subscriptions > 0 &&
                  gettext("incl. %{fee} of subscriptions", fee: money(@summary.subscriptions, @summary.currency))
              } />
            <.stat label={gettext("To bill")} value={money(@summary.totals.billable, @summary.currency)}
              sub={
                @summary.totals.list != @summary.totals.cost &&
                  gettext("at API prices: %{list}", list: money(@summary.totals.list, @summary.currency))
              }
              accent={@summary.totals.billable > @summary.totals.cost && "text-green-400"} />
          </div>

          <div>
            <div class="mb-2 font-mono text-[11px] font-normal uppercase tracking-[.18em] text-zinc-600">{gettext("By cycle")}</div>
            <%!-- The empty state is its own block, not a `colspan` row: inside the table it
                  would inherit the 640px min width and scroll out of sight on a phone. --%>
            <div :if={@summary.buckets == []} class="rounded-xl border border-zinc-800 px-3 py-6 text-center text-base text-zinc-500">
              {gettext("No usage recorded yet here.")}
            </div>
            <div :if={@summary.buckets != []} class="overflow-x-auto rounded-xl border border-zinc-800">
              <table class="w-full min-w-[720px] text-base">
                <thead class="border-b border-zinc-800 text-left">
                  <tr>
                    <th class={[th(), "px-3 py-3"]}>{gettext("Cycle")}</th>
                    <th class={[th(), "px-3 py-3 text-right"]}>{gettext("Input")}</th>
                    <th class={[th(), "px-3 py-3 text-right"]} title={gettext("Part of the text the provider already had saved from before, so it charges less for it")}>{gettext("Cached")}</th>
                    <th class={[th(), "px-3 py-3 text-right"]}>{gettext("Output")}</th>
                    <th class={[th(), "px-3 py-3 text-right"]}>{gettext("Total")}</th>
                    <th class={[th(), "px-3 py-3 text-right"]}>{gettext("Cost")}</th>
                    <th class={[th(), "px-3 py-3 text-right"]}>{gettext("To bill")}</th>
                  </tr>
                </thead>
                <tbody>
                  <tr :for={b <- Enum.reverse(@summary.buckets)} class="border-t border-zinc-800/70">
                    <td class="px-3 py-2 font-mono text-sm text-zinc-300">{b.key}</td>
                    <td class="px-3 py-2 text-right text-zinc-400">{tokens(b.in)}</td>
                    <td class="px-3 py-2 text-right text-zinc-500">{tokens(b.cached)}</td>
                    <td class="px-3 py-2 text-right text-zinc-400">{tokens(b.out)}</td>
                    <td class="px-3 py-2 text-right">{tokens(b.total)}</td>
                    <td class="px-3 py-2 text-right text-zinc-400">{money(b.cost, @summary.currency)}</td>
                    <td class="px-3 py-2 text-right font-medium">{money(b.billable, @summary.currency)}</td>
                  </tr>
                </tbody>
              </table>
            </div>
          </div>

          <%!-- "By project" only renders under the "all" scope; a fixed 3-column grid would
                leave a hole where it isn't there. --%>
          <div class={["grid gap-5", (@scope == "all" && "lg:grid-cols-3") || "lg:grid-cols-2"]}>
            <.breakdown :if={@scope == "all"} title={gettext("By project")} currency={@summary.currency}
              rows={Enum.map(@summary.by_project, &%{key: &1.key, total: &1.total, cost: &1.billable})} />
            <.breakdown title={gettext("By model")} currency={@summary.currency}
              rows={Enum.map(@summary.by_model, &%{key: &1.key, total: &1.total, cost: &1.cost})} />
            <.breakdown title={gettext("By agent")} currency={@summary.currency}
              rows={Enum.map(@summary.by_agent, &%{key: &1.key, total: &1.total, cost: &1.cost})} />
          </div>

          <div>
            <div class="mb-2 font-mono text-[11px] font-normal uppercase tracking-[.18em] text-zinc-600">{gettext("By message")}</div>
            <p class="mb-2 text-sm text-zinc-500">
              {gettext("One line per message received. One message often needs several model calls.")}
            </p>

            <div :if={@runs == []} class="rounded-xl border border-zinc-800 px-3 py-6 text-center text-base text-zinc-500">
              {gettext("No messages recorded yet here.")}
            </div>

            <div :if={@runs != []} class="overflow-x-auto rounded-xl border border-zinc-800">
              <table class="w-full min-w-[720px] text-[14px]">
                <thead class="border-b border-zinc-800 text-left">
                  <tr>
                    <th class="w-6 py-3 pl-3 pr-0"><span class="sr-only">{gettext("Expand")}</span></th>
                    <th class={[th(), "px-3 py-3"]}>{gettext("When")}</th>
                    <th class={[th(), "px-3 py-3"]}>{gettext("Agent")}</th>
                    <th class={[th(), "px-3 py-3"]}>{gettext("Came from")}</th>
                    <th class={[th(), "px-3 py-3"]}>{gettext("Tools")}</th>
                    <th class={[th(), "px-3 py-3 text-right"]}>{gettext("Calls")}</th>
                    <th class={[th(), "px-3 py-3 text-right"]}>{gettext("Took")}</th>
                    <th class={[th(), "px-3 py-3 text-right"]}>{gettext("To bill")}</th>
                  </tr>
                </thead>
                <tbody>
                  <%= for run <- @runs do %>
                    <%!-- A bare clickable `<tr>` is unreachable by keyboard and shows nothing
                          that says it opens. The chevron is the affordance; `role`/`tabindex`
                          plus the keydown below make Enter and Space work like the click. --%>
                    <tr
                      phx-click="toggle_run"
                      phx-keydown="toggle_run"
                      phx-value-id={run["id"]}
                      tabindex="0"
                      role="button"
                      aria-expanded={to_string(open?(@open_run, run["id"]))}
                      class="group cursor-pointer border-t border-zinc-800/70 hover:bg-zinc-800/40 focus:bg-zinc-800/40 focus:outline-none focus-visible:ring-1 focus-visible:ring-orange-500/60"
                    >
                      <td class="w-6 py-2 pl-3 pr-0">
                        <.icon
                          name="hero-chevron-right"
                          class={[
                            "size-4 text-zinc-600 transition-transform group-hover:text-zinc-400",
                            open?(@open_run, run["id"]) && "rotate-90"
                          ]}
                        />
                      </td>
                      <td class="px-3 py-2 font-mono text-sm text-zinc-400">{run_time(run["at"])}</td>
                      <td class="px-3 py-2 truncate text-zinc-300">{Pepe.Project.label(run["agent"])}</td>
                      <td class="px-3 py-2 text-sm text-zinc-500">{source_label(run["source"])}</td>
                      <td class="px-3 py-2 text-sm text-zinc-400">
                        {(run["tools"] == [] && gettext("none")) || Enum.join(Enum.uniq(run["tools"]), ", ")}
                      </td>
                      <td class="px-3 py-2 text-right">{money_of(@run_money, run["id"], :calls)}</td>
                      <td class="px-3 py-2 text-right text-sm text-zinc-500">{duration(run["ms"])}</td>
                      <td class="px-3 py-2 text-right font-medium">
                        {money(money_of(@run_money, run["id"], :billable), @summary.currency)}
                      </td>
                    </tr>
                    <tr :if={open?(@open_run, run["id"])} class="border-t border-zinc-800/70 bg-zinc-950/60">
                      <td colspan="8" class="px-3 py-3">
                        <div class="mb-2 text-sm text-zinc-500">
                          {gettext("Every model call this message needed, in order")}
                        </div>
                        <div :for={call <- @open_run["calls"]} class="flex items-center justify-between gap-3 py-1 text-sm">
                          <span class="min-w-0 truncate font-mono text-zinc-400">{call["model"]}</span>
                          <span class="flex shrink-0 items-center gap-4">
                            <span class="text-zinc-500">{gettext("%{n} tokens", n: tokens(call["in"] + call["out"]))}</span>
                            <span :if={(call["cached"] || 0) > 0} class="text-zinc-600">
                              {gettext("%{n} cached", n: tokens(call["cached"]))}
                            </span>
                            <span class="w-24 text-right">{money(call["billable"], @summary.currency)}</span>
                          </span>
                        </div>
                        <div :if={@open_run["calls"] == []} class="py-1 text-sm text-zinc-600">
                          {gettext("No model call recorded for this message.")}
                        </div>
                      </td>
                    </tr>
                  <% end %>
                </tbody>
              </table>
            </div>
          </div>
        </div>
      </main>
    </div>
    """
  end

  defp money_of(run_money, id, field) do
    case Map.get(run_money, id) do
      nil -> if field == :calls, do: 0, else: 0.0
      totals -> Map.fetch!(totals, field)
    end
  end

  defp open?(nil, _id), do: false
  defp open?(open_run, id), do: open_run["id"] == id

  # Same formatter and same format string as Traces' `fmt_at/1`: both screens list the same
  # runs, and this one used to render raw UTC, so the two disagreed outside UTC.
  defp run_time(at), do: local_datetime(at, "%Y-%m-%d %H:%M:%S")

  # Deliberately a copy of `traces_live.ex`'s `source_label/1` rather than a shared helper:
  # the two are being edited in parallel. Fold them together in a later pass.
  defp source_label("cron"), do: gettext("Schedule")
  defp source_label("eval"), do: gettext("Eval")
  defp source_label("heartbeat"), do: gettext("Heartbeat")
  defp source_label("manual"), do: gettext("Manual")
  defp source_label("cli"), do: "CLI"
  defp source_label("api"), do: "API"
  defp source_label("telegram"), do: "Telegram"
  defp source_label(other) when is_binary(other), do: String.capitalize(other)
  defp source_label(_), do: gettext("Manual")

  defp duration(nil), do: "-"
  defp duration(ms) when ms < 1_000, do: "#{ms}ms"
  defp duration(ms), do: "#{Float.round(ms / 1000, 1)}s"

  @impl true
  def handle_event("set_granularity", %{"g" => g}, socket) when is_map_key(@granularities, g) do
    {:noreply, socket |> assign(granularity: g) |> load_summary()}
  end

  # The row is focusable and bound to `phx-keydown`, so every keystroke on it arrives here.
  # Only the two keys that activate a button count; the rest must fall through untouched.
  def handle_event("toggle_run", %{"key" => key}, socket) when key not in ["Enter", " "],
    do: {:noreply, socket}

  # The breakdown is only loaded when a row is opened: a page of runs would otherwise read
  # and price every call behind every one of them just to render the collapsed rows.
  def handle_event("toggle_run", %{"id" => id}, socket) do
    if socket.assigns.open_run && socket.assigns.open_run["id"] == id do
      {:noreply, assign(socket, open_run: nil)}
    else
      {:noreply, assign(socket, open_run: %{"id" => id, "calls" => run_calls(socket, id)})}
    end
  end

  def handle_event("refresh_prices", _p, socket) do
    parent = self()
    Task.start(fn -> send(parent, {:prices_refreshed, Pricing.refresh()}) end)
    {:noreply, assign(socket, refreshing: true)}
  end

  def handle_event("set_scope", params, socket),
    do: {:noreply, set_scope(socket, params, "/usage")}

  def handle_event("toggle_new_project", _p, socket),
    do: {:noreply, assign(socket, new_project: !socket.assigns.new_project)}

  def handle_event("project_add", params, socket), do: {:noreply, add_project(socket, params)}

  defp run_calls(socket, id) do
    socket |> scope_arg() |> Log.entries_for_run(id) |> Pepe.Usage.price_entries()
  end

  @impl true
  def handle_info({:prices_refreshed, result}, socket) do
    socket =
      case result do
        {:ok, count} ->
          put_flash(socket, :info, gettext("Refreshed %{count} live prices.", count: count))

        {:error, _} ->
          put_flash(socket, :error, gettext("Couldn't refresh prices. Check the connection."))
      end

    # Runs reload too: their money is priced from the same cache the refresh just replaced,
    # so leaving them alone would show new prices above and old prices below.
    {:noreply,
     socket
     |> assign(refreshing: false, cache_info: Pricing.cache_info())
     |> load_summary()
     |> load_runs()}
  end
end
