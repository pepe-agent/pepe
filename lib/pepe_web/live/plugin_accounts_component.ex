defmodule PepeWeb.PluginAccountsComponent do
  @moduledoc """
  The named accounts of a plugin, inside its Configure dialog on the Plugins page: list,
  add, change and delete them. Which agents may use each one is chosen on the agent
  (`PepeWeb.PluginAccountsPicker`). See `Pepe.Plugins.Accounts`.
  """
  use PepeWeb, :live_component
  use Gettext, backend: Pepe.Gettext

  import PepeWeb.DashUI

  alias Pepe.Plugins.Accounts

  @impl true
  def update(assigns, socket) do
    {:ok,
     socket
     |> assign(assigns)
     |> assign(schema: Pepe.Plugins.config_schema(assigns.plugin))
     # A re-render of the page must not close a form somebody is typing in.
     |> assign_new(:editing, fn -> nil end)
     |> assign_new(:values, fn -> %{} end)
     |> assign_new(:error, fn -> nil end)
     |> load()}
  end

  defp load(socket), do: assign(socket, accounts: Accounts.list(socket.assigns.plugin))

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id} class="space-y-3 border-t border-zinc-800 px-4 py-4 sm:px-6">
      <div class="font-semibold">{gettext("Other accounts")}</div>
      <p class={hlp()}>
        {gettext("The settings above are the default account. Add one for each other account, then choose on each agent which it may use.")}
      </p>

      <div :for={name <- @accounts} class="flex items-center justify-between gap-2 rounded-lg border border-zinc-800 px-3 py-2">
        <span class="font-mono">{name}</span>
        <span class="flex gap-1">
          <button type="button" phx-click="edit" phx-value-name={name} phx-target={@myself} class={btn_ghost()}>{gettext("Edit")}</button>
          <button type="button" phx-click="delete" phx-value-name={name} phx-target={@myself}
            data-confirm={gettext("Delete the account %{name}?", name: name)}
            class={[btn_ghost(), "text-red-400 hover:text-red-300"]}>{gettext("Delete")}</button>
        </span>
      </div>

      <button :if={is_nil(@editing)} type="button" phx-click="new" phx-target={@myself} class={btn_ghost()}>
        {gettext("Add an account")}
      </button>

      <form :if={@editing} id={"#{@id}-form"} phx-submit="save" phx-target={@myself} class="space-y-3 rounded-lg border border-zinc-800 p-3">
        <div>
          <label class={lbl()}>{gettext("Account name")}</label>
          <input name="account" value={if @editing == :new, do: "", else: @editing} readonly={@editing != :new} class={[fld(), "font-mono"]} />
          <p class={hlp()}>{gettext("Lowercase letters, digits, - or _.")}</p>
        </div>
        <div :for={f <- @schema}>
          <label class={lbl()}>{f["label"]}</label>
          <input name={"cfg[" <> f["key"] <> "]"} value={to_string(@values[f["key"]] || "")} class={[fld(), f["type"] == "secret" && "font-mono"]} />
          <p :if={f["hint"]} class={hlp()}>{f["hint"]}</p>
          <p :if={f["per_account"] != true} class={hlp()}>{gettext("Leave empty to use the default account's.")}</p>
        </div>
        <p :if={@error} class="text-sm text-red-400">{@error}</p>
        <div class="flex gap-2">
          <button type="submit" class={btn()}>{gettext("Save account")}</button>
          <button type="button" phx-click="close" phx-target={@myself} class={btn_ghost()}>{gettext("Cancel")}</button>
        </div>
      </form>
    </div>
    """
  end

  @impl true
  def handle_event("new", _params, socket), do: {:noreply, assign(socket, editing: :new, values: %{}, error: nil)}

  def handle_event("edit", %{"name" => name}, socket),
    do: {:noreply, assign(socket, editing: name, values: Accounts.saved(socket.assigns.plugin, name), error: nil)}

  def handle_event("close", _params, socket), do: {:noreply, assign(socket, editing: nil, error: nil)}

  def handle_event("delete", %{"name" => name}, socket) do
    Accounts.delete(socket.assigns.plugin, name)
    {:noreply, socket |> assign(editing: nil) |> load()}
  end

  def handle_event("save", params, socket) do
    %{plugin: plugin, editing: editing, schema: schema} = socket.assigns
    name = if editing == :new, do: String.trim(params["account"] || ""), else: editing
    # Only the fields the form shows; an emptied one is removed from the account.
    changes = Map.new(schema, &{&1["key"], String.trim(to_string(get_in(params, ["cfg", &1["key"]])))})

    result =
      if editing == :new,
        do: Accounts.create(plugin, name, changes),
        else: Accounts.change(plugin, name, changes)

    case result do
      :ok -> {:noreply, socket |> assign(editing: nil, error: nil) |> load()}
      {:error, reason} -> refuse(load(socket), changes, reason(reason))
    end
  end

  defp reason(:already_exists), do: gettext("That account already exists.")
  defp reason(:unknown_account), do: gettext("That account was deleted in the meantime.")
  defp reason(_), do: gettext("Use lowercase letters, digits, - or _ for the name, and not \"default\".")

  # Keep what was typed on screen next to the reason.
  defp refuse(socket, values, error), do: {:noreply, assign(socket, values: values, error: error)}
end
