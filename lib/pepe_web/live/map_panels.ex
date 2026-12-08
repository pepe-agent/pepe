defmodule PepeWeb.MapPanels do
  @moduledoc """
  The two ways of reading an agent without opening it, on top of `PepeWeb.MapLive`'s
  picture: the side panel for one agent, and the comparison tables for all of them.
  """
  use PepeWeb, :html
  use Gettext, backend: Pepe.Gettext

  import PepeWeb.DashUI

  alias Pepe.AgentMap
  alias Pepe.Project
  alias Pepe.Tools

  @doc "The side panel: one agent's channels, relations and every tool, on and off."
  attr :agent, :map, required: true
  attr :agents, :list, required: true, doc: "every agent on the map"
  attr :tool_names, :list, required: true
  attr :show_off, :boolean, required: true

  def drawer(assigns) do
    others = Enum.reject(assigns.agents, &(&1.name == assigns.agent.name))
    assigns = assign(assigns, others: others, groups: AgentMap.categories(assigns.tool_names))

    ~H"""
    <aside
      id="map-drawer"
      aria-label={short(@agent.name)}
      phx-window-keydown="close"
      phx-key="Escape"
      class="fixed inset-y-0 right-0 z-30 flex w-full max-w-[26rem] flex-col border-l border-zinc-800 bg-zinc-950 shadow-2xl shadow-black/40"
    >
      <header class="flex items-start justify-between gap-3 border-b border-zinc-800 px-5 py-4">
        <div class="min-w-0">
          <div class="truncate text-xl font-semibold text-zinc-100">{short(@agent.name)}</div>
          <div class="truncate text-sm text-zinc-500">
            {gettext("Project: %{project}", project: Project.of(@agent.name))}, {@agent.model || gettext("default model")}
          </div>
          <div :if={@agent.description} class="mt-1 text-sm text-zinc-400">{@agent.description}</div>
        </div>
        <button phx-click="close" aria-label={gettext("Close")} class="rounded-lg p-1.5 text-zinc-500 transition hover:bg-white/5 hover:text-zinc-100">
          <.icon name="hero-x-mark" class="size-5" />
        </button>
      </header>

      <div class="min-h-0 flex-1 space-y-6 overflow-y-auto px-5 py-5">
        <section>
          <h3 class={eyebrow()}>{gettext("Gets messages from")}</h3>
          <p :if={@agent.entries == []} class="mt-2 text-sm text-zinc-500">{gettext("No channel of its own.")}</p>
          <ul class="mt-2 space-y-1.5">
            <li :for={e <- @agent.entries} class={["text-sm", (e.public? && "text-red-300") || "text-zinc-300"]}>
              <span class="flex items-center gap-2">
                <.icon name={entry_icon(e)} class="size-4 shrink-0" />
                <span class="truncate">{entry_label(e)}</span>
                <span :if={e.public?} class="ml-auto shrink-0 text-xs">{gettext("open to anyone")}</span>
              </span>
              <span :if={e.anyone_approves?} class="block pl-6 text-xs text-orange-300">{gettext("Anyone who talks there can approve actions.")}</span>
            </li>
          </ul>
        </section>

        <section>
          <h3 class={eyebrow()}>{gettext("Other agents")}</h3>
          <p :if={@others == []} class="mt-2 text-sm text-zinc-500">{gettext("It is the only agent.")}</p>
          <table :if={@others != []} class="mt-2 w-full text-sm">
            <thead>
              <tr class="text-left text-xs text-zinc-600">
                <th class="py-1 font-normal"></th>
                <th class="w-20 py-1 text-center font-normal">{gettext("sends to")}</th>
                <th class="w-20 py-1 text-center font-normal">{gettext("manages")}</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={o <- @others} class="border-t border-zinc-800/70">
                <td class="py-1.5">
                  <button phx-click="focus" phx-value-agent={o.name} class="text-zinc-200 hover:text-orange-300">{short(o.name)}</button>
                </td>
                <td class="text-center"><.yes_no on={o.name in @agent.messages} /></td>
                <td class="text-center"><.yes_no on={o.name in @agent.manages} /></td>
              </tr>
            </tbody>
          </table>
          <p class="mt-2 text-xs leading-relaxed text-zinc-500">{manage_note(@agent)}</p>
        </section>

        <section>
          <h3 class={eyebrow()}>{gettext("Permission")}</h3>
          <p class={["mt-2 text-sm", (@agent.auto_approve == [] && "text-zinc-400") || "text-orange-300"]}>{approval_line(@agent.auto_approve)}</p>
        </section>

        <section>
          <div class="flex items-center justify-between gap-3">
            <h3 class={eyebrow()}>{gettext("Tools")} ({length(@agent.tools)}/{length(@tool_names)})</h3>
            <button phx-click="toggle_off" class="text-xs text-orange-400 hover:text-orange-300">
              {(@show_off && gettext("Only the ones on")) || gettext("Show the ones off")}
            </button>
          </div>
          <div :for={{category, names} <- @groups} :if={@show_off or Enum.any?(names, &(&1 in @agent.tools))} class="mt-3">
            <div class="text-xs text-zinc-500">{category_label(category)}</div>
            <div class="mt-1.5 flex flex-wrap gap-1.5">
              <span
                :for={name <- names}
                :if={@show_off or name in @agent.tools}
                title={Tools.summary(name)}
                class={[
                  "rounded-md border px-1.5 py-0.5 font-mono text-[12px]",
                  (name in @agent.tools && "border-orange-400/40 bg-orange-400/10 text-orange-200") || "border-zinc-800 text-zinc-600 line-through"
                ]}
              >
                {name}
              </span>
            </div>
          </div>
          <p :if={@agent.tools == [] and not @show_off} class="mt-2 text-sm text-zinc-500">{gettext("No tools. It can only talk.")}</p>
        </section>
      </div>

      <footer class="border-t border-zinc-800 px-5 py-3">
        <.link navigate="/agents?scope=all" class="text-sm text-orange-400 hover:text-orange-300">{gettext("Edit in Agents")}</.link>
      </footer>
    </aside>
    """
  end

  @doc "Every agent side by side: who talks to and manages whom, then tool by tool."
  attr :agents, :list, required: true
  attr :tool_names, :list, required: true
  attr :show_off, :boolean, required: true

  def compare(assigns) do
    used = assigns.agents |> Enum.flat_map(& &1.tools) |> MapSet.new()
    names = Enum.filter(assigns.tool_names, &(assigns.show_off or MapSet.member?(used, &1)))
    assigns = assign(assigns, groups: AgentMap.categories(names))

    ~H"""
    <div class="space-y-5">
      <section class="overflow-x-auto rounded-[14px] border border-zinc-800">
        <div class="flex flex-wrap items-baseline justify-between gap-2 px-4 pt-3">
          <h2 class="text-base font-semibold">{gettext("Who talks to and manages whom")}</h2>
          <span class="flex flex-wrap items-center gap-x-4 gap-y-1 text-xs text-zinc-500">
            <span>{gettext("Read each row: the agent on the left, towards the one on top.")}</span>
            <span class="inline-flex items-center gap-1"><.icon name="hero-chat-bubble-left-ellipsis" class="size-4 text-orange-400" />{gettext("sends to")}</span>
            <span class="inline-flex items-center gap-1"><.icon name="hero-wrench" class="size-4 text-teal-ink" />{gettext("manages")}</span>
          </span>
        </div>
        <table class="mt-2 min-w-full text-sm">
          <thead>
            <tr>
              <th class="sticky left-0 bg-zinc-950"></th>
              <th :for={a <- @agents} class="px-3 py-2 text-center font-medium text-zinc-400">{short(a.name)}</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={from <- @agents} class="border-t border-zinc-800 hover:bg-white/[.03]">
              <th class="sticky left-0 whitespace-nowrap bg-zinc-950 px-4 py-2 text-left font-medium">
                <button phx-click="focus" phx-value-agent={from.name} class="text-zinc-200 hover:text-orange-300">{short(from.name)}</button>
              </th>
              <td :for={to <- @agents} class="px-3 py-2 text-center">
                <span :if={from.name == to.name} class="text-zinc-800">/</span>
                <span :if={from.name != to.name} class="inline-flex justify-center gap-1.5">
                  <span :if={to.name in from.messages} title={gettext("sends to")} class="text-orange-400">
                    <.icon name="hero-chat-bubble-left-ellipsis" class="size-4" />
                  </span>
                  <span :if={to.name in from.manages} title={gettext("manages")} class="text-teal-ink">
                    <.icon name="hero-wrench" class="size-4" />
                  </span>
                  <span :if={to.name not in from.messages and to.name not in from.manages} class="text-zinc-700">·</span>
                </span>
              </td>
            </tr>
          </tbody>
        </table>
      </section>

      <section class="overflow-x-auto rounded-[14px] border border-zinc-800">
        <div class="flex flex-wrap items-baseline justify-between gap-2 px-4 pt-3">
          <h2 class="text-base font-semibold">{gettext("Tools, agent by agent")}</h2>
          <button phx-click="toggle_off" class="text-xs text-orange-400 hover:text-orange-300">
            {(@show_off && gettext("Hide tools nobody has")) || gettext("Show tools nobody has")}
          </button>
        </div>
        <table class="mt-2 min-w-full text-sm">
          <thead>
            <tr>
              <th class="sticky left-0 bg-zinc-950"></th>
              <th :for={a <- @agents} class="px-3 py-2 text-center font-medium text-zinc-400">{short(a.name)}</th>
            </tr>
          </thead>
          <tbody :for={{category, names} <- @groups}>
            <tr class="border-t border-zinc-800 bg-zinc-900/60">
              <th colspan={length(@agents) + 1} class={[eyebrow(), "px-4 py-1.5 text-left"]}>{category_label(category)}</th>
            </tr>
            <tr :for={name <- names} class="border-t border-zinc-800/60 hover:bg-white/[.03]">
              <th title={Tools.summary(name)} class="sticky left-0 whitespace-nowrap bg-zinc-950 px-4 py-1.5 text-left font-mono text-[12.5px] font-normal text-zinc-300">{name}</th>
              <td :for={a <- @agents} class="px-3 py-1.5 text-center"><.yes_no on={name in a.tools} /></td>
            </tr>
          </tbody>
        </table>
      </section>
    </div>
    """
  end

  attr :on, :boolean, required: true

  defp yes_no(assigns) do
    ~H"""
    <span :if={@on} class="text-teal-ink"><.icon name="hero-check" class="size-4" /><span class="sr-only">{gettext("Yes")}</span></span>
    <span :if={!@on} class="text-zinc-700">·<span class="sr-only">{gettext("No")}</span></span>
    """
  end

  defp manage_note(%{tools: tools} = agent) do
    cond do
      "manage_pepe" in tools ->
        gettext("It has manage_pepe, so it can change any agent, whatever this list says.")

      agent.manages != [] and not Enum.any?(tools, &(&1 in ~w(manage_agent manage_channel))) ->
        gettext("Allowed to manage, but it has no tool to do it.")

      true ->
        gettext("Managing means changing that agent's settings.")
    end
  end

  defp approval_line([]), do: gettext("Asks before running anything that needs permission.")

  defp approval_line(grants) do
    if "*" in grants,
      do: gettext("Runs any tool without asking."),
      else: gettext("Runs without asking: %{tools}", tools: Enum.join(grants, ", "))
  end

  def short(name), do: Project.name_of(name)

  def entry_icon(%{kind: :telegram}), do: "hero-paper-airplane"
  def entry_icon(%{kind: :webhook}), do: "hero-chat-bubble-left-right"
  def entry_icon(%{kind: :widget}), do: "hero-globe-alt"
  def entry_icon(%{kind: :api}), do: "hero-key"
  def entry_icon(%{kind: :schedule}), do: "hero-clock"
  def entry_icon(%{kind: :watch}), do: "hero-eye"
  def entry_icon(%{kind: :bound}), do: "hero-arrow-uturn-right"

  def entry_label(%{kind: :telegram, name: "default"}), do: "Telegram"
  def entry_label(%{kind: :telegram, name: name}), do: "Telegram: #{name}"
  def entry_label(%{kind: :webhook, name: name}), do: String.capitalize(name)
  def entry_label(%{kind: :widget, name: name}), do: gettext("Site widget: %{name}", name: name)
  def entry_label(%{kind: :api, name: name}), do: gettext("API key: %{name}", name: name)
  def entry_label(%{kind: :schedule, count: n}), do: ngettext("1 scheduled task", "%{count} scheduled tasks", n)
  def entry_label(%{kind: :watch, count: n}), do: ngettext("1 watch", "%{count} watches", n)

  def entry_label(%{kind: :bound, name: surface, count: n}),
    do:
      ngettext("1 %{channel} conversation set to it", "%{count} %{channel} conversations set to it", n, channel: String.capitalize(surface))

  def category_label(:terminal), do: gettext("Terminal and code")
  def category_label(:database), do: gettext("Database")
  def category_label(:files), do: gettext("Files")
  def category_label(:web), do: gettext("Web")
  def category_label(:agents), do: gettext("Working with other agents")
  def category_label(:settings), do: gettext("Settings and administration")
  def category_label(:other), do: gettext("Other")
end
