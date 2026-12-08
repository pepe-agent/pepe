defmodule PepeWeb.BoardLive do
  @moduledoc """
  Board section: durable task/work-item cards, grouped by status. Mechanics only: the
  agent-facing actions (claim/complete/block/comment/link) live in `Pepe.Tools.Board`; this
  page is the human side: create a board or card, claim one, unblock or archive one. See
  `Pepe.Board` for the full state machine.
  """
  use PepeWeb, :live_view
  use Gettext, backend: Pepe.Gettext

  import PepeWeb.DashUI
  import PepeWeb.DashData

  alias Ecto.Changeset
  alias Pepe.Board
  alias Pepe.Config

  @impl true
  def mount(params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Pepe.PubSub, Board.events_topic())

    {:ok,
     assign(socket,
       page_title: "Pepe: Board",
       scope: params["scope"] || "all",
       projects: Config.project_slugs(),
       new_project: false,
       boards: scoped_boards(params["scope"] || "all"),
       selected: nil,
       cards: [],
       show_archived: false,
       creating_board: false,
       creating_card: false,
       board_form: board_form(%{}),
       card_form: card_form(%{}),
       # Derived from Pepe.Board, never a second hardcoded list here: a status added to the
       # pipeline gets a column on this page for free instead of silently rendering nowhere.
       statuses: Board.statuses()
     )}
  end

  # A card changed somewhere else (the tool, the scheduler): refresh if we're looking at
  # its board, or just the board list's counts otherwise. No per-event diffing: a full
  # re-fetch of one board's (small) card list is cheap and never drifts.
  @impl true
  def handle_info({:board_event, _card_id, _event}, socket) do
    {:noreply,
     assign(socket,
       boards: scoped_boards(socket.assigns.scope),
       cards: (socket.assigns.selected && Config.board_cards_for(socket.assigns.selected)) || []
     )}
  end

  defp scoped_boards(scope), do: Config.boards() |> Enum.filter(&in_scope?(&1.id, scope))

  defp board_changeset(attrs) do
    types = %{name: :string, project: :string, auto_dispatch: :boolean, claim_timeout_s: :integer}

    {%{}, types}
    |> Changeset.cast(attrs, Map.keys(types))
    |> Changeset.validate_required([:name])
  end

  defp board_form(attrs), do: to_form(board_changeset(attrs), as: :board)

  defp card_changeset(attrs) do
    types = %{title: :string, body: :string, assignee: :string, priority: :integer}

    {%{}, types}
    |> Changeset.cast(attrs, Map.keys(types))
    |> Changeset.validate_required([:title])
  end

  defp card_form(attrs), do: to_form(card_changeset(attrs), as: :card)

  defp column(cards, status), do: Enum.filter(cards, &(&1.status == status))

  defp parse_tri_state("true"), do: true
  defp parse_tri_state("false"), do: false
  defp parse_tri_state(_), do: nil

  defp parse_tri_state_select("on"), do: true
  defp parse_tri_state_select("off"), do: false
  defp parse_tri_state_select(_), do: nil

  # Not `parse_iterations/1`: that one folds 0 into nil ("no limit"), which is right for an
  # iteration cap but backwards here. `Board.create_board/1` turns a nil `claim_timeout_s`
  # into the 1800s default, so a typed 0 - which this field's own help text promises means
  # "never" - would have silently become a 30-minute timeout, the exact opposite.
  # `Board.reclaim_if_timed_out/2` already treats a stored 0 as "never"; this stores it.
  # Blank or unparseable still means nil, i.e. "leave it at the default".
  defp parse_timeout_s(v) do
    case v |> to_string() |> String.trim() |> Integer.parse() do
      {n, _} when n >= 0 -> n
      _ -> nil
    end
  end

  defp project_options(projects), do: [{gettext("Principal"), ""} | Enum.map(projects, &{&1, &1})]

  defp project_value(scope) when scope in ["all", "root"], do: ""
  defp project_value(scope), do: scope

  defp column_label("triage"), do: gettext("To review")
  defp column_label("todo"), do: gettext("To do")
  defp column_label("ready"), do: gettext("Ready")
  defp column_label("running"), do: gettext("Running")
  defp column_label("blocked"), do: gettext("Blocked")
  defp column_label("done"), do: gettext("Done")
  # A status added to `Board.statuses/0` without a label here shows its raw name rather than
  # crashing the page - visible enough to get fixed, harmless until it is.
  defp column_label(status), do: status

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.flash_group flash={@flash} />
    <div class={shell_cls()}>
      <.sidebar active="board" scope={@scope} projects={@projects} new_project={@new_project} />
      <main class="flex min-w-0 flex-1 flex-col">
        <.view_header active="board"
          icon="🗂️"
          title={gettext("Board")}
          desc={gettext("Task cards that agents (or you) pick up and finish. Work carries on even after a restart.")}
        >
          <button :if={@selected && !@creating_card} phx-click="card_new" class={btn()}>{gettext("+ New card")}</button>
          <button :if={@creating_card} phx-click="card_cancel" class={btn_ghost()}>&larr; {gettext("Back")}</button>
          <button :if={@selected && !@creating_card} phx-click="board_back" class={btn_ghost()}>&larr; {gettext("All boards")}</button>
          <button :if={!@selected and !@creating_board} phx-click="board_new" class={btn()}>{gettext("+ New board")}</button>
          <button :if={@creating_board} phx-click="board_cancel" class={btn_ghost()}>&larr; {gettext("Back")}</button>
        </.view_header>

        <div :if={@creating_board} class="page-body min-h-0 flex-1 overflow-y-auto px-4 pb-8 pt-1 sm:px-8 xl:px-14">
          <%!-- One field rhythm for both forms on this page: every field is a block ending in
                `mb-4`, whether it comes from `.input` (which carries its own) or is hand-rolled
                (which then wears it explicitly). The form itself adds no `space-y-*`, so the two
                kinds can't end up 16px apart on one row and 32px on the next. --%>
          <div class="max-w-3xl">
            <.form id="board-form" for={@board_form} phx-submit="board_create">
              <.form_section title={gettext("+ New board")}>
              <.input field={@board_form[:name]} label={gettext("Name")} placeholder={gettext("Engineering")} />
              <.input type="select" id="board-project" name="board[project]" label={gettext("Project")}
                value={project_value(@scope)} options={project_options(@projects)} />
              <div class="mb-4">
                <label class="flex cursor-pointer items-start gap-2.5 text-sm text-zinc-300">
                  <input type="checkbox" name="board[auto_dispatch]" value="true" class={[checkbox_cls(), "mt-0.5 shrink-0"]} />
                  <span>
                    <span class="block font-medium">{gettext("Starts on its own")}</span>
                    <span class={[hlp(), "block"]}>{gettext("On: a card that has an assignee and is ready starts on its own. Off: someone has to take it first.")}</span>
                  </span>
                </label>
              </div>
              <div class="mb-4">
                <label class={lbl()} for="board-claim-timeout">{gettext("Time limit to finish a card (seconds)")}</label>
                <input id="board-claim-timeout" type="number" min="0" name="board[claim_timeout_s]" value="1800" class={fld()} />
                <p class={hlp()}>{gettext("A card being worked on for longer than this is flagged as stuck. 0 means never.")}</p>
              </div>
              <div class="flex gap-2 border-t border-zinc-800 pt-4">
                <button type="submit" class={btn()}>{gettext("Create board")}</button>
                <button type="button" phx-click="board_cancel" class={btn_ghost()}>{gettext("Cancel")}</button>
              </div>
              </.form_section>
            </.form>
          </div>
        </div>

        <div :if={@creating_card} class="page-body min-h-0 flex-1 overflow-y-auto px-4 pb-8 pt-1 sm:px-8 xl:px-14">
          <div class="max-w-3xl">
            <.form id="card-form" for={@card_form} phx-submit="card_create">
              <.form_section title={gettext("+ New card")}>
              <.input field={@card_form[:title]} label={gettext("Title")} placeholder={gettext("Fix the checkout timeout")} />
              <.input field={@card_form[:body]} type="textarea" rows="3" label={gettext("What needs doing")}
                placeholder={gettext("Write everything the assignee needs. It does not see any chat, so this is all it knows.")} />
              <%!-- Column gap only: each cell already ends in its own `mb-4`, which is what
                    separates this row from the next. --%>
              <div class="grid gap-x-3 sm:grid-cols-2">
                <div class="mb-4">
                  <label class={lbl()} for="card-assignee">{gettext("Assignee")}</label>
                  <select id="card-assignee" name="card[assignee]" class={fld()}>
                    <option value="">{gettext("(unassigned)")}</option>
                    <option :for={a <- scoped_agent_names(@scope)} value={a}>{Pepe.Project.label(a)}</option>
                  </select>
                </div>
                <div class="mb-4">
                  <label class={lbl()} for="card-priority">{gettext("Priority")}</label>
                  <input id="card-priority" type="number" name="card[priority]" value="0" class={fld()} />
                  <p class={hlp()}>{gettext("Higher numbers go first (0 is normal)")}</p>
                </div>
              </div>
              <div class="mb-4">
                <label class={lbl()} for="card-auto-dispatch">{gettext("Starts on its own")} <span class="text-zinc-600">{gettext("(overrides the board's setting)")}</span></label>
                <select id="card-auto-dispatch" name="card[auto_dispatch]" class={fld()}>
                  <option value="">{gettext("Same as the board")}</option>
                  <option value="true">{gettext("On for this card")}</option>
                  <option value="false">{gettext("Off for this card")}</option>
                </select>
              </div>
              <div class="flex gap-2 border-t border-zinc-800 pt-4">
                <button type="submit" class={btn()}>{gettext("Create card")}</button>
                <button type="button" phx-click="card_cancel" class={btn_ghost()}>{gettext("Cancel")}</button>
              </div>
              </.form_section>
            </.form>
          </div>
        </div>

        <div :if={!@selected and !@creating_board and !@creating_card} class="page-body flex-1 space-y-3 overflow-y-auto px-4 pb-8 pt-1 sm:px-8 xl:px-14">
          <div :for={b <- @boards} class={[card(), "cursor-pointer"]} phx-click="board_select" phx-value-id={b.id}>
            <div class="flex flex-col gap-2 sm:flex-row sm:items-center sm:justify-between">
              <div class="min-w-0">
                <span class="font-medium">{b.name}</span>
                <span class="ml-2 text-sm text-zinc-500">{b.id}</span>
                <span :if={b.auto_dispatch} class="ml-2 rounded bg-orange-700/40 px-1.5 text-sm text-orange-300">{gettext("starts on its own")}</span>
              </div>
              <button phx-click="board_remove" phx-value-id={b.id} data-confirm={gettext("Remove board %{name}? Cards on it must be deleted first.", name: b.name)}
                class={[btn_ghost(), "shrink-0 text-red-400 hover:text-red-300"]}>✕</button>
            </div>
            <div class="mt-1 text-sm text-zinc-500">
              {ngettext("%{count} card", "%{count} cards", length(Config.board_cards_for(b.id)))}
            </div>
          </div>
          <.empty_state :if={@boards == []}>{gettext("No boards yet. Create one with “+ New board”.")}</.empty_state>
        </div>

        <div :if={@selected && !@creating_card} class="flex-1 overflow-x-auto overflow-y-auto px-4 pb-8 pt-1 sm:px-8 xl:px-14">
          <div class="mb-4 flex items-center gap-3">
            <span class="text-lg font-semibold">{Enum.find(@boards, &(&1.id == @selected)) |> then(& &1 && &1.name)}</span>
            <label class="flex items-center gap-1.5 text-sm text-zinc-400">
              <input type="checkbox" checked={@show_archived} phx-click="toggle_archived" class="accent-orange-500" /> {gettext("Show archived")}
            </label>
          </div>
          <%!-- The empty state replaces the columns rather than trailing them: a board with no
                cards would otherwise show six empty headers before saying there's nothing here. --%>
          <.empty_state :if={@cards == []}>{gettext("No cards yet. Create one with “+ New card”.")}</.empty_state>
          <div :if={@cards != []} class="flex gap-4">
            <div :for={status <- @statuses} class="w-72 shrink-0">
              <div class="mb-2 flex items-center gap-2 font-mono text-[11px] font-normal uppercase tracking-[.18em] text-zinc-500">
                {column_label(status)} <span class="text-zinc-600">{length(column(@cards, status))}</span>
              </div>
              <div class="space-y-3">
                <div :for={c <- column(@cards, status)} class={card()}>
                  <div class="font-medium">{c.title}</div>
                  <div class="mt-0.5 text-sm text-zinc-500">{c.id}</div>
                  <div :if={c.assignee} class="mt-1 text-sm text-zinc-400">{gettext("assignee")}: {Pepe.Project.in_sentence(c.assignee)}</div>
                  <div :if={c.priority != 0} class="text-sm text-zinc-500">{gettext("priority")}: {c.priority}</div>
                  <div :if={c.depends_on != []} class="text-sm text-zinc-500">{gettext("depends on")}: {Enum.join(c.depends_on, ", ")}</div>
                  <div :if={c.status == "running" and c.claimed_by} class="text-sm text-zinc-500">{gettext("taken by")}: {c.claimed_by}</div>
                  <div :if={c.block_reason} class="mt-1 text-sm text-amber-400">⚠ {c.block_reason}</div>
                  <div class="mt-2 flex items-center gap-1.5 text-sm text-zinc-500">
                    {gettext("starts on its own")}:
                    <select phx-change="card_set_auto_dispatch" phx-value-id={c.id} name="value" class={fld_sm()}>
                      <option value="inherit" selected={is_nil(c.auto_dispatch)}>{gettext("same as board")}</option>
                      <option value="on" selected={c.auto_dispatch == true}>{gettext("on")}</option>
                      <option value="off" selected={c.auto_dispatch == false}>{gettext("off")}</option>
                    </select>
                  </div>
                  <div class="mt-2 flex gap-1.5 text-sm">
                    <button :if={c.status == "ready"} phx-click="card_claim" phx-value-id={c.id} class={btn_ghost()}>{gettext("Take it")}</button>
                    <button :if={c.status == "blocked"} phx-click="card_unblock" phx-value-id={c.id} class={btn_ghost()}>{gettext("Unblock")}</button>
                    <button :if={c.status in ["running", "blocked", "done"]} phx-click="card_archive" phx-value-id={c.id}
                      data-confirm={c.status == "running" && gettext("This card is still running. Archive it anyway?")}
                      class={[btn_ghost(), "text-red-400 hover:text-red-300"]}>{gettext("Archive")}</button>
                  </div>
                </div>
              </div>
            </div>
            <div :if={@show_archived} class="w-72 shrink-0">
              <div class="mb-2 font-mono text-[11px] font-normal uppercase tracking-[.18em] text-zinc-500">
                {gettext("Archived")} <span class="text-zinc-600">{length(column(@cards, "archived"))}</span>
              </div>
              <div class="space-y-3">
                <div :for={c <- column(@cards, "archived")} class={[card(), "opacity-60"]}>
                  <div class="font-medium">{c.title}</div>
                  <div class="mt-0.5 text-sm text-zinc-500">{c.id}</div>
                  <button phx-click="card_unarchive" phx-value-id={c.id} class={[btn_ghost(), "mt-2"]}>{gettext("Unarchive")}</button>
                </div>
              </div>
            </div>
          </div>
        </div>
      </main>
    </div>
    """
  end

  @impl true
  def handle_event("board_new", _p, socket),
    do: {:noreply, assign(socket, creating_board: true, board_form: board_form(%{}))}

  def handle_event("board_cancel", _p, socket), do: {:noreply, assign(socket, creating_board: false)}

  def handle_event("board_create", %{"board" => p}, socket) do
    cs = %{board_changeset(p) | action: :validate}

    if cs.valid? do
      attrs = %{
        name: Changeset.get_field(cs, :name),
        project: blank(p["project"]),
        auto_dispatch: p["auto_dispatch"] == "true",
        claim_timeout_s: parse_timeout_s(p["claim_timeout_s"])
      }

      case Board.create_board(attrs) do
        {:ok, board} ->
          {:noreply,
           socket
           |> assign(
             boards: scoped_boards(socket.assigns.scope),
             creating_board: false,
             selected: board.id,
             cards: Config.board_cards_for(board.id)
           )
           |> put_flash(:info, gettext("Board created."))}

        {:error, :already_exists} ->
          {:noreply, put_flash(socket, :error, gettext("A board with that name already exists there."))}
      end
    else
      {:noreply, assign(socket, board_form: to_form(cs, as: :board))}
    end
  end

  def handle_event("board_select", %{"id" => id}, socket),
    do: {:noreply, assign(socket, selected: id, cards: Config.board_cards_for(id), show_archived: false)}

  def handle_event("board_back", _p, socket), do: {:noreply, assign(socket, selected: nil, cards: [])}

  def handle_event("board_remove", %{"id" => id}, socket) do
    case Board.delete_board(id) do
      :ok ->
        {:noreply, assign(socket, boards: scoped_boards(socket.assigns.scope))}

      {:error, {:not_empty, n}} ->
        {:noreply, put_flash(socket, :error, gettext("This board has %{n} card(s). Delete them first.", n: n))}
    end
  end

  def handle_event("toggle_archived", _p, socket), do: {:noreply, assign(socket, show_archived: !socket.assigns.show_archived)}

  def handle_event("card_new", _p, socket), do: {:noreply, assign(socket, creating_card: true, card_form: card_form(%{}))}
  def handle_event("card_cancel", _p, socket), do: {:noreply, assign(socket, creating_card: false)}

  def handle_event("card_create", %{"card" => p}, socket) do
    cs = %{card_changeset(p) | action: :validate}

    if cs.valid? do
      attrs = %{
        board: socket.assigns.selected,
        title: Changeset.get_field(cs, :title),
        body: Changeset.get_field(cs, :body),
        assignee: blank(p["assignee"]),
        priority: parse_iterations(p["priority"]) || 0,
        auto_dispatch: parse_tri_state(p["auto_dispatch"])
      }

      case Board.create_card(attrs) do
        {:ok, _card} ->
          {:noreply,
           socket
           |> assign(creating_card: false, cards: Config.board_cards_for(socket.assigns.selected))
           |> put_flash(:info, gettext("Card created."))}

        {:error, _reason} ->
          {:noreply, put_flash(socket, :error, gettext("Could not create the card."))}
      end
    else
      {:noreply, assign(socket, card_form: to_form(cs, as: :card))}
    end
  end

  def handle_event("card_claim", %{"id" => id}, socket) do
    Board.claim(id, "dashboard")
    {:noreply, assign(socket, cards: Config.board_cards_for(socket.assigns.selected))}
  end

  def handle_event("card_set_auto_dispatch", %{"id" => id, "value" => value}, socket) do
    Board.set_auto_dispatch(id, parse_tri_state_select(value))
    {:noreply, assign(socket, cards: Config.board_cards_for(socket.assigns.selected))}
  end

  def handle_event("card_unblock", %{"id" => id}, socket) do
    Board.unblock(id)
    {:noreply, assign(socket, cards: Config.board_cards_for(socket.assigns.selected))}
  end

  def handle_event("card_archive", %{"id" => id}, socket) do
    Board.archive(id, force: true)
    {:noreply, assign(socket, cards: Config.board_cards_for(socket.assigns.selected))}
  end

  def handle_event("card_unarchive", %{"id" => id}, socket) do
    Board.unarchive(id)
    {:noreply, assign(socket, cards: Config.board_cards_for(socket.assigns.selected))}
  end

  def handle_event("set_scope", params, socket),
    do: {:noreply, set_scope(socket, params, "/board")}

  def handle_event("toggle_new_project", _p, socket),
    do: {:noreply, assign(socket, new_project: !socket.assigns.new_project)}

  def handle_event("project_add", params, socket), do: {:noreply, add_project(socket, params)}
end
