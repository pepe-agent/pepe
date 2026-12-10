defmodule PepeWeb.ScheduledLive do
  @moduledoc "Scheduled tasks (cron) section: recurring agent jobs."
  use PepeWeb, :live_view
  use Gettext, backend: Pepe.Gettext

  import PepeWeb.DashUI
  import PepeWeb.DashData
  import PepeWeb.AiFill, only: [ai_star: 1, ai_popup: 1]

  alias Ecto.Changeset
  alias Pepe.Config
  alias PepeWeb.AiFill

  @impl true
  def mount(params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Pepe.PubSub, Pepe.Cron.runs_topic())

    {:ok,
     assign(socket,
       page_title: "Pepe: Scheduled",
       scope: params["scope"] || "all",
       projects: Config.project_slugs(),
       new_project: false,
       crons: Config.crons(),
       cron_custom: false,
       ai: AiFill.init(),
       running: MapSet.new(),
       creating: false,
       viewing_log: nil,
       edit_cron: nil,
       deliver: "none",
       kind: "prompt",
       wake: false,
       form: cron_form(%{})
     )}
  end

  @impl true
  def handle_async({:ai_fill, field}, {:ok, {:ok, value}}, socket) do
    {:noreply, assign(socket, ai: AiFill.put(socket.assigns.ai, field, value))}
  end

  def handle_async({:ai_fill, _field}, _result, socket) do
    {:noreply,
     socket
     |> assign(ai: %{socket.assigns.ai | busy: false})
     |> put_flash(:error, gettext("AI couldn't produce a valid value. Try rephrasing."))}
  end

  @impl true
  def handle_info({:cron_run, :started, id}, socket),
    do: {:noreply, assign(socket, running: MapSet.put(socket.assigns.running, id))}

  def handle_info({:cron_run, :finished, id}, socket),
    do: {:noreply, assign(socket, running: MapSet.delete(socket.assigns.running, id), crons: Config.crons())}

  # A slot came round while the previous run was still going, so it was not run. The one still
  # running keeps its badge; what changes is the history, which now carries the skip, and the
  # skip is the thing worth seeing: it says this job takes longer than its own schedule allows.
  def handle_info({:cron_run, :skipped, _id}, socket),
    do: {:noreply, assign(socket, crons: Config.crons())}

  defp cron_changeset(attrs) do
    types = %{name: :string, prompt: :string, command: :string, then: :string, schedule: :string}
    script? = attrs["kind"] == "script"
    # A script only needs words for the agent when it wakes it; otherwise it is all command.
    required = if script?, do: [:name, :command] ++ if(attrs["wake"] == "true", do: [:prompt], else: []), else: [:name, :prompt]

    {%{}, types}
    |> Changeset.cast(attrs, Map.keys(types))
    |> Changeset.validate_required(required)
  end

  defp cron_form(attrs), do: to_form(cron_changeset(attrs), as: :cron)

  # The schedule of the cron being edited (or nil), for pre-selecting the preset option.
  defp cron_sched(nil), do: nil
  defp cron_sched(cron), do: cron.schedule

  # A preset schedule matches one of the dropdown options; anything else is "custom".
  @cron_presets ["0 8 * * *", "0 * * * *", "*/15 * * * *", "0 9 * * 1", "0 0 1 * *"]

  # The chat id has to be typed by hand when the operator picked "a Telegram chat by id", or when
  # the saved target is a chat whose session is no longer around to be offered in the dropdown.
  # Returns the id to prefill (possibly ""), or nil when no hand-typed id is in play.
  defp manual_chat("telegram"), do: ""

  defp manual_chat("telegram:" <> id = target) do
    if target in telegram_targets(), do: nil, else: id
  end

  defp manual_chat(_deliver), do: nil

  # "telegram" is only the UI affordance for typing an id; with no id there is nowhere to send.
  defp cron_deliver(params) do
    case deliver_from(params) do
      "telegram" -> "none"
      other -> other
    end
  end

  # Run log for the dedicated log view (full output, newest first) and the card summary.
  defp cron_log_entries(id), do: Pepe.Cron.Log.tail(id, 50)
  defp cron_last(id), do: List.first(Pepe.Cron.Log.tail(id, 1))

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.flash_group flash={@flash} />
    <div class={shell_cls()}>
      <.sidebar active="cron" scope={@scope} projects={@projects} new_project={@new_project} />
      <main class="flex min-w-0 flex-1 flex-col">
        <.view_header active="cron"
          icon="🕒"
          title={gettext("Scheduled tasks")}
          desc={gettext("An agent does the same job on a schedule and reports the result. Only runs while Pepe is running.")}
        >
          <button :if={!@creating and !@viewing_log} phx-click="cron_new" class={btn()}>{gettext("+ New task")}</button>
          <button :if={@creating} phx-click="cron_cancel" class={btn_ghost()}>&larr; {gettext("Back to tasks")}</button>
          <button :if={@viewing_log} phx-click="cron_log_close" class={btn_ghost()}>&larr; {gettext("Back to tasks")}</button>
        </.view_header>

        <div :if={@creating} class="page-body min-h-0 flex-1 overflow-y-auto px-4 pb-8 pt-1 sm:px-8 xl:px-14">
          <div class="max-w-3xl">
            <.form id="cron-form" for={@form} phx-submit="cron_create" phx-change="cron_validate" class="space-y-4">
              <.form_section title={if @edit_cron, do: gettext("Edit %{name}", name: @edit_cron.name), else: gettext("+ New task")}>
              <div :if={@form.errors != []} class="rounded-lg border border-red-900/60 bg-red-950/30 px-3.5 py-2.5 text-sm text-red-300">
                {gettext("Please fix the errors below.")}
              </div>
              <div>
                <label class={lbl()} for="cron_name">{gettext("Name")}</label>
                <input id="cron_name" name="cron[name]" value={@form[:name].value}
                  placeholder={gettext("Daily XML check")} class={fld()} />
                <p :if={e = @form.errors[:name]} class="mt-1.5 text-sm text-red-400">{elem(e, 0)}</p>
              </div>
              <div :if={@kind in ["prompt", "script"]}>
                <label class={lbl()} for="cron_kind">{gettext("How it runs")}</label>
                <select id="cron_kind" name="cron[kind]" class={fld()}>
                  <option value="prompt" selected={@kind == "prompt"}>{gettext("The AI does it every time")}</option>
                  <option value="script" selected={@kind == "script"}>{gettext("A script checks, with no AI")}</option>
                </select>
                <p :if={@kind == "script"} class={hlp()}>
                  {gettext("The script runs in the agent's workspace. If it prints nothing, nothing happens and nothing is spent.")}
                </p>
              </div>
              <div :if={@kind == "script"}>
                <label class={lbl()} for="cron_command">{gettext("Script")}</label>
                <textarea id="cron_command" name="cron[command]" rows="3" spellcheck="false"
                  placeholder="./check-followups.sh" class={[fld(), "font-mono text-[13px]"]}>{@form[:command].value}</textarea>
                <p :if={e = @form.errors[:command]} class="mt-1.5 text-sm text-red-400">{elem(e, 0)}</p>
                <p class={hlp()}>{gettext("It should keep its own record of what it already handled. A non-zero exit counts as a failed run.")}</p>
                <label class="mt-3 flex items-center gap-2 text-sm text-zinc-300">
                  <input type="checkbox" name="cron[wake]" value="true" checked={@wake} class="size-4 rounded border-zinc-600 bg-zinc-900" />
                  {gettext("When it prints something, let the AI decide what to do")}
                </label>
                <div :if={@wake} class="mt-3">
                  <label class={lbl()}>{gettext("Who decides")}</label>
                  <select name="cron[wake_agent]" class={fld()}>
                    <option value="" selected={@edit_cron == nil or @edit_cron.wake_agent in [nil, ""]}>{gettext("The same agent that runs the script")}</option>
                    <option :for={a <- scoped_agent_names(@scope)} value={a} selected={@edit_cron && @edit_cron.wake_agent == a}>{Pepe.Project.label(a)}</option>
                  </select>
                  <p class={hlp()}>{gettext("Pick another agent when the one with the shell should not be the one that talks. It needs no shell of its own.")}</p>
                  <label class={[lbl(), "mt-3"]} for="cron_then">{gettext("Then, once it answered")}</label>
                  <textarea id="cron_then" name="cron[then]" rows="2" spellcheck="false"
                    class={[fld(), "font-mono text-[13px]"]}>{@form[:then].value}</textarea>
                  <p class={hlp()}>{gettext("Optional. A script that runs after the answer, with what the check printed and the answer as JSON on stdin. Re-check and send from here.")}</p>
                </div>
              </div>
              <div :if={@kind != "script" or @wake}>
                <label class={lbl()} for="cron_prompt">
                  {if @kind == "script", do: gettext("What the AI should do with what the script printed"), else: gettext("What to do")}
                </label>
                <textarea id="cron_prompt" name="cron[prompt]" rows="3"
                  placeholder={gettext("Check the 06:00 XML load and report anything off.")} class={fld()}>{@form[:prompt].value}</textarea>
                <p :if={e = @form.errors[:prompt]} class="mt-1.5 text-sm text-red-400">{elem(e, 0)}</p>
                <p class={hlp()}>{gettext("(starts fresh each time, it does not remember past chats)")}</p>
              </div>
              <div class="grid gap-3 sm:grid-cols-2">
                <div>
                  <label class={lbl()}>{gettext("When")}</label>
                  <select name="cron[schedule]" class={fld()}>
                    <option value="0 8 * * *" selected={cron_sched(@edit_cron) == "0 8 * * *"}>{gettext("Every day at 08:00")}</option>
                    <option value="0 * * * *" selected={cron_sched(@edit_cron) == "0 * * * *"}>{gettext("Every hour")}</option>
                    <option value="*/15 * * * *" selected={cron_sched(@edit_cron) == "*/15 * * * *"}>{gettext("Every 15 minutes")}</option>
                    <option value="0 9 * * 1" selected={cron_sched(@edit_cron) == "0 9 * * 1"}>{gettext("Every Monday 09:00")}</option>
                    <option value="0 0 1 * *" selected={cron_sched(@edit_cron) == "0 0 1 * *"}>{gettext("First of the month")}</option>
                    <option value="custom" selected={@cron_custom}>{gettext("Custom...")}</option>
                  </select>
                  <div :if={@cron_custom} class="mt-2 flex items-start gap-2">
                    <input name="cron[schedule_custom]"
                      value={AiFill.value(@ai, "cron[schedule_custom]", @edit_cron && @edit_cron.schedule)}
                      placeholder="*/5 * * * *" class={[fld(), "font-mono"]} />
                    <.ai_star field="cron[schedule_custom]" kind="cron" ai={@ai}
                      placeholder={gettext("e.g. every weekday at 9:30")} />
                  </div>
                  <p :if={se = @form.source.errors[:schedule]} class="mt-1.5 text-sm text-red-400">{elem(se, 0)}</p>
                  <p :if={@cron_custom} class={hlp()}>
                    {gettext("5 fields: minute, hour, day, month, weekday. For example \"30 9 * * 1-5\" is 09:30 on weekdays.")}
                  </p>
                </div>
                <div>
                  <label class={lbl()}>{gettext("Timezone")}</label>
                  <select name="cron[timezone]" class={fld()}>
                    <option :for={tz <- timezone_options()} value={tz} selected={@edit_cron && @edit_cron.timezone == tz}>{tz}</option>
                  </select>
                </div>
              </div>
              <div class="grid gap-3 sm:grid-cols-2">
                <div>
                  <label class={lbl()}>{gettext("Agent")}</label>
                  <select name="cron[agent]" class={fld()}>
                    <option :for={a <- scoped_agent_names(@scope)} value={a} selected={@edit_cron && @edit_cron.agent == a}>{Pepe.Project.label(a)}</option>
                  </select>
                </div>
                <div>
                  <label class={lbl()}>{gettext("Model")}</label>
                  <select name="cron[model]" class={fld()}>
                    <option value="" selected={@edit_cron && @edit_cron.model in [nil, ""]}>{gettext("Agent's default")}</option>
                    <option :for={m <- model_names()} value={m} selected={@edit_cron && @edit_cron.model == m}>{m}</option>
                  </select>
                </div>
              </div>
              <div>
                <label class={lbl()}>{gettext("Send the result to")}</label>
                <select name="cron[deliver]" class={fld()}>
                  <option value="none" selected={@deliver in ["none", nil, ""]}>{gettext("Nowhere (just keep the history)")}</option>
                  <option value="log" selected={@deliver == "log"}>{gettext("The app log")}</option>
                  <option :for={t <- telegram_targets()} value={t} selected={@deliver == t}>{deliver_label(t)}</option>
                  <option value="telegram" selected={manual_chat(@deliver) != nil}>{gettext("A Telegram chat by id")}</option>
                </select>
                <div :if={chat = manual_chat(@deliver)} class="mt-3">
                  <label class={lbl()} for="cron_deliver_chat">{gettext("Telegram chat id")}</label>
                  <input id="cron_deliver_chat" name="cron[deliver_chat]" value={chat}
                    placeholder="123456789" class={fld()} />
                  <p class={hlp()}>{gettext("Send /whoami to the bot to get it. If left blank, the result is not sent anywhere.")}</p>
                </div>
              </div>
              <div class="flex gap-2 border-t border-zinc-800 pt-4">
                <button type="submit" class={btn()}>{if @edit_cron, do: gettext("Save"), else: gettext("Create task")}</button>
                <button type="button" phx-click="cron_cancel" class={btn_ghost()}>{gettext("Cancel")}</button>
              </div>
              </.form_section>
            </.form>
            <.ai_popup ai={@ai} models={model_names()} default_model={Config.default_model_name()} />
          </div>
        </div>

        <div :if={@viewing_log} class="page-body min-h-0 flex-1 overflow-y-auto px-4 pb-8 pt-1 sm:px-8 xl:px-14">
          <% cron = Enum.find(@crons, &(&1.id == @viewing_log)) %>
          <p :if={is_nil(cron)} class="text-base text-zinc-500">
            {gettext("This task no longer exists. Go back to the list to pick another one.")}
          </p>
          <div :if={cron} class="max-w-3xl">
            <div class="text-lg font-semibold">{cron.name}</div>
            <div class="mt-0.5 text-sm text-zinc-500"><code>{cron.schedule}</code>, {cron.timezone}, {Pepe.Project.label(cron.agent)}{model_suffix(cron.model)}</div>

            <details class="group mt-4 rounded-lg border border-zinc-800 bg-zinc-900/40">
              <summary class="flex cursor-pointer items-center gap-2 px-3 py-2 text-sm font-medium text-zinc-400 hover:text-zinc-200">
                <span class="text-zinc-600 transition group-open:rotate-90">▸</span> {gettext("Instructions")}
              </summary>
              <pre :if={cron.kind == "script"} class="whitespace-pre-wrap border-t border-zinc-800 p-3 font-mono text-sm text-zinc-300">{cron.command}</pre>
              <pre :if={cron.prompt not in [nil, ""]} class="whitespace-pre-wrap border-t border-zinc-800 p-3 text-sm text-zinc-300">{cron.prompt}</pre>
            </details>

            <div class="mt-6 border-t border-zinc-800 pt-5">
              <div class="mb-3 flex items-baseline gap-2">
                <span class="font-mono text-[11px] font-normal uppercase tracking-[.18em] text-zinc-500">{gettext("Run log")}</span>
                <span class="text-sm text-zinc-600">{length(cron_log_entries(@viewing_log))}</span>
              </div>
              <.empty_state :if={cron_log_entries(@viewing_log) == []}>{gettext("No runs yet.")}</.empty_state>
              <p :if={cron.kind == "script" and cron.last_run} class="mb-3 text-sm text-zinc-500">
                {gettext("Last checked %{when}. Runs that found nothing are not listed here.", when: learn_date(cron.last_run))}
              </p>
              <div :for={e <- cron_log_entries(@viewing_log)} class="mb-3 rounded-xl border border-zinc-800 bg-zinc-900/30 p-4">
                <div class="mb-2 flex items-center gap-2 border-b border-zinc-800/70 pb-2 text-sm">
                  <.ok_icon ok={!!e["ok"]} />
                  <span class="font-medium text-zinc-300">{learn_date(e["at"])}</span>
                  <span class="text-zinc-500">{e["source"]}</span>
                  <span :if={e["woke"]} class="rounded-[4px] bg-orange-400/10 px-1.5 text-[11px] font-medium text-orange-300">{gettext("AI woken")}</span>
                </div>
                <pre class="max-h-96 overflow-auto whitespace-pre-wrap text-base leading-relaxed text-zinc-300">{e["output"]}</pre>
              </div>
            </div>
          </div>
        </div>

        <div :if={!@creating and !@viewing_log} class="page-body flex-1 space-y-3 overflow-y-auto px-4 pb-8 pt-1 sm:px-8 xl:px-14">
          <% shown = scoped_by_agent(@crons, @scope, & &1.agent) %>
          <div :for={c <- shown} class={card()}>
            <div class="flex flex-col gap-2 sm:flex-row sm:items-center sm:justify-between">
              <div class="min-w-0">
                <span class="font-medium">{c.name}</span>
                <span class={[tag((c.enabled && :ok) || :muted), "ml-2"]}>
                  {(c.enabled && gettext("enabled")) || gettext("disabled")}
                </span>
                <span :if={MapSet.member?(@running, c.id)} class="ml-2 inline-flex items-center gap-1.5 align-middle text-sm font-medium text-orange-300">
                  <span class="relative flex h-2 w-2">
                    <span class="absolute inline-flex h-full w-full animate-ping rounded-full bg-orange-400 opacity-75"></span>
                    <span class="relative inline-flex h-2 w-2 rounded-full bg-orange-400"></span>
                  </span>
                  {gettext("running")}
                </span>
              </div>
              <div class="flex shrink-0 flex-wrap gap-1 text-sm">
                <button phx-click="cron_run" phx-value-id={c.id} disabled={MapSet.member?(@running, c.id)}
                  class={[btn_ghost(), "disabled:opacity-50"]}>
                  {if MapSet.member?(@running, c.id), do: gettext("Running..."), else: gettext("Run now")}
                </button>
                <button phx-click="cron_log" phx-value-id={c.id} class={btn_ghost()}>{gettext("Log")}</button>
                <button phx-click="cron_edit" phx-value-id={c.id} class={btn_ghost()}>{gettext("Edit")}</button>
                <button phx-click="cron_toggle" phx-value-id={c.id} class={btn_ghost()}>{(c.enabled && gettext("Disable")) || gettext("Enable")}</button>
                <button phx-click="cron_remove" phx-value-id={c.id} data-confirm={gettext("Remove scheduled task %{name}?", name: c.name)} class={[btn_ghost(), "text-red-400 hover:text-red-300"]}>✕</button>
              </div>
            </div>
            <.meta_list class="mt-4">
              <:item label={gettext("When")}><span class="font-mono text-[13px] text-zinc-400">{c.schedule}</span> <span class="text-zinc-500">{c.timezone}, {gettext("next")} {cron_next(c)}</span></:item>
              <:item :if={c.kind == "script"} label={gettext("Script")}>
                <span class="font-mono text-[13px] text-zinc-400">{String.slice(c.command || "", 0, 80)}</span>
                <span class="text-zinc-500">{if c.wake, do: gettext("no AI until it prints something"), else: gettext("no AI")}</span>
              </:item>
              <:item :if={Pepe.Cron.frequent_ai?(c)} label={gettext("Cost")}>
                <span class="text-orange-300">{gettext("AI call on every run, about %{count} a day", count: Pepe.Cron.runs_per_day(c.schedule))}</span>
              </:item>
              <:item label={gettext("Agent:")}>{Pepe.Project.in_sentence(c.agent)}{model_suffix(c.model)} <span class="text-zinc-500">→ {deliver_label(c.deliver)}</span></:item>
              <:item :if={cron_last(c.id)} label={gettext("Last run")}>
                <.ok_icon ok={!!cron_last(c.id)["ok"]} class="mr-1.5 align-[-3px]" /> {learn_date(cron_last(c.id)["at"])}
                <button phx-click="cron_log" phx-value-id={c.id} class="ml-2 text-orange-400 hover:text-orange-300">{gettext("See log")}</button>
              </:item>
            </.meta_list>
          </div>
          <.empty_state :if={shown == []}>
            {if @scope == "all",
              do: gettext("No scheduled tasks yet. Create one with “+ New task”."),
              else: gettext("No scheduled tasks in this project yet. Create one with “+ New task”.")}
          </.empty_state>
        </div>
      </main>
    </div>
    """
  end

  @impl true
  def handle_event("cron_run", %{"id" => id}, socket) do
    case Config.get_cron(id) do
      nil ->
        {:noreply, put_flash(socket, :error, gettext("Task not found."))}

      cron ->
        # Fire and forget: the live "running" state is driven by the PubSub lifecycle
        # events `Pepe.Cron.run` broadcasts, so a scheduler-fired run lights up too.
        Task.start(fn -> Pepe.Cron.run(cron, :manual) end)
        {:noreply, socket}
    end
  end

  def handle_event("cron_toggle", %{"id" => id}, socket) do
    case Config.get_cron(id) do
      nil ->
        {:noreply, socket}

      cron ->
        Config.put_cron(%{cron | enabled: !cron.enabled})
        {:noreply, assign(socket, crons: Config.crons())}
    end
  end

  def handle_event("cron_remove", %{"id" => id}, socket) do
    Config.delete_cron(id)
    Pepe.Cron.Log.delete(id)
    viewing = if socket.assigns.viewing_log == id, do: nil, else: socket.assigns.viewing_log
    {:noreply, assign(socket, crons: Config.crons(), viewing_log: viewing)}
  end

  def handle_event("cron_new", _p, socket),
    do:
      {:noreply,
       assign(socket,
         creating: true,
         viewing_log: nil,
         edit_cron: nil,
         deliver: "none",
         kind: "prompt",
         wake: false,
         form: cron_form(%{}),
         cron_custom: false
       )}

  def handle_event("cron_log", %{"id" => id}, socket),
    do: {:noreply, assign(socket, viewing_log: id, creating: false)}

  def handle_event("cron_log_close", _p, socket),
    do: {:noreply, assign(socket, viewing_log: nil)}

  def handle_event("cron_edit", %{"id" => id}, socket) do
    case Config.get_cron(id) do
      nil ->
        {:noreply, put_flash(socket, :error, gettext("Task not found."))}

      cron ->
        {:noreply,
         assign(socket,
           creating: true,
           viewing_log: nil,
           edit_cron: cron,
           deliver: cron.deliver,
           kind: cron.kind,
           wake: cron.wake,
           form:
             cron_form(%{
               "name" => cron.name,
               "prompt" => cron.prompt,
               "command" => cron.command,
               "then" => cron.then,
               "kind" => cron.kind,
               "wake" => to_string(cron.wake)
             }),
           cron_custom: cron.schedule not in @cron_presets
         )}
    end
  end

  def handle_event("cron_cancel", _p, socket),
    do: {:noreply, assign(socket, creating: false, edit_cron: nil)}

  def handle_event("cron_validate", %{"cron" => p}, socket) do
    cs = %{cron_changeset(p) | action: :validate}

    {:noreply,
     assign(socket,
       form: to_form(cs, as: :cron),
       kind: p["kind"] || socket.assigns.kind,
       wake: p["wake"] == "true",
       cron_custom: p["schedule"] == "custom",
       deliver: Map.get(p, "deliver", socket.assigns.deliver)
     )}
  end

  def handle_event("cron_create", %{"cron" => p}, socket) do
    schedule =
      if p["schedule"] == "custom",
        do: String.trim(p["schedule_custom"] || ""),
        else: p["schedule"]

    cs =
      p
      |> Map.put("schedule", schedule)
      |> cron_changeset()
      |> validate_cron_schedule(schedule)

    if cs.valid? do
      editing = socket.assigns.edit_cron
      Config.put_cron(build_cron(p, cs, schedule, editing))

      {:noreply,
       socket
       |> assign(crons: Config.crons(), creating: false, edit_cron: nil)
       |> put_flash(:info, (editing && gettext("Task updated.")) || gettext("Task created."))}
    else
      {:noreply, assign(socket, form: to_form(%{cs | action: :validate}, as: :cron))}
    end
  end

  def handle_event("ai_toggle", %{"field" => field} = p, socket),
    do: {:noreply, assign(socket, ai: AiFill.toggle(socket.assigns.ai, field, p["kind"], p["placeholder"] || ""))}

  def handle_event("ai_generate", %{"field" => field, "kind" => kind, "desc" => desc, "model" => model}, socket) do
    cond do
      desc == "" ->
        {:noreply, put_flash(socket, :error, gettext("Describe what you want first."))}

      model in [nil, ""] ->
        {:noreply, put_flash(socket, :error, gettext("Add a model first."))}

      true ->
        {:noreply,
         socket
         |> assign(ai: %{socket.assigns.ai | busy: true})
         |> start_async({:ai_fill, field}, fn -> AiFill.generate(kind, desc, model) end)}
    end
  end

  def handle_event("set_scope", params, socket),
    do: {:noreply, set_scope(socket, params, "/cron")}

  def handle_event("toggle_new_project", _p, socket),
    do: {:noreply, assign(socket, new_project: !socket.assigns.new_project)}

  def handle_event("project_add", params, socket), do: {:noreply, add_project(socket, params)}

  defp build_cron(p, cs, schedule, editing) do
    name = Changeset.get_field(cs, :name)
    base = editing || %Pepe.Config.Cron{}
    script? = p["kind"] == "script"

    # Editing keeps whatever the form does not show (a flow or graph task's own settings).
    %{
      base
      | id: (editing && editing.id) || new_cron_id(name),
        name: name,
        agent: blank(p["agent"]) || Config.default_agent_name(),
        prompt: Changeset.get_field(cs, :prompt),
        kind: cron_kind(editing, script?),
        schedule: schedule,
        timezone: blank(p["timezone"]) || Config.default_timezone(),
        model: blank(p["model"]),
        deliver: cron_deliver(p),
        enabled: keep_enabled(editing)
    }
    |> Map.merge(script_fields(p, cs, script?))
  end

  # What only a script task has: its command, and whether and how it wakes an agent.
  defp script_fields(p, cs, script?) do
    wake? = script? and p["wake"] == "true"

    %{
      command: if(script?, do: Changeset.get_field(cs, :command)),
      wake: wake?,
      wake_agent: if(wake?, do: blank(p["wake_agent"])),
      then: if(wake?, do: blank(p["then"]))
    }
  end

  # The form only switches between the two kinds it knows; a flow or graph task stays what it is.
  defp cron_kind(%{kind: kind}, _script?) when kind not in ["prompt", "script"], do: kind
  defp cron_kind(_editing, true), do: "script"
  defp cron_kind(_editing, false), do: "prompt"

  # Preserve the enabled flag when editing; new tasks start enabled.
  defp keep_enabled(nil), do: true
  defp keep_enabled(editing), do: editing.enabled

  defp validate_cron_schedule(cs, schedule) do
    case Pepe.Cron.parse(schedule) do
      {:error, msg} -> Changeset.add_error(cs, :schedule, gettext("Invalid: %{msg}", msg: msg))
      _ -> cs
    end
  end
end
