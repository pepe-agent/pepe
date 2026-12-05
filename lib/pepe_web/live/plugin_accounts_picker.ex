defmodule PepeWeb.PluginAccountsPicker do
  @moduledoc """
  Which accounts of each plugin an agent may use, as checkboxes on the agent form. Shown
  only for a plugin that has named accounts. See `Pepe.Plugins.Accounts`.
  """
  use Phoenix.Component
  use Gettext, backend: Pepe.Gettext

  import PepeWeb.DashUI

  alias Pepe.Plugins.Accounts

  @doc """
  The plugins with something to choose: named accounts, or a list on the agent (so that one
  left with no account can still be given the default back).
  """
  def plugins(grants) do
    for %{name: name} <- Pepe.Plugins.packages(),
        Accounts.supported?(name),
        accounts = Accounts.list(name),
        accounts != [] or Map.has_key?(grants, name),
        do: {name, accounts}
  end

  @doc """
  What the form shows after a change, before saving. Every shown plugin keeps its list as
  checked, "only the default" included: dropping it here would hide the boxes of a plugin with
  no named account, and the choice with them.
  """
  def merge(grants, params) when is_map(params) do
    Enum.reduce(params, grants || %{}, fn {plugin, values}, acc -> Map.put(acc, plugin, checked(values)) end)
  end

  def merge(grants, _params), do: grants || %{}

  @doc """
  The grants to save: `live` (as stored right now) with only the plugins the operator actually
  changed since the editor `opened`. A box that is merely still checked on an old screen must
  not give back an account taken away in the meantime.
  """
  def changes(live, opened, params) when is_map(params), do: Enum.reduce(params, live || %{}, &put_changed(&1, &2, opened || %{}))
  def changes(live, _opened, _params), do: live || %{}

  defp put_changed({plugin, _values} = posted, live, opened) do
    chosen = put_checked(posted, opened)

    cond do
      same?(chosen[plugin], opened[plugin]) -> live
      Map.has_key?(chosen, plugin) -> Map.put(live, plugin, chosen[plugin])
      true -> Map.delete(live, plugin)
    end
  end

  defp same?(a, b) when is_list(a) and is_list(b), do: Enum.sort(a) == Enum.sort(b)
  defp same?(a, b), do: a == b

  defp put_checked({plugin, values}, grants), do: Accounts.write_grant(grants, plugin, checked(values))

  defp checked(values) do
    list = values |> List.wrap() |> Enum.reject(&(&1 == ""))
    if "*" in list, do: ["*"], else: list
  end

  attr :grants, :map, required: true

  def picker(assigns) do
    assigns = assign(assigns, :plugins, plugins(assigns.grants || %{}))

    ~H"""
    <div :for={{plugin, accounts} <- @plugins} id={"agent-accounts-#{plugin}"}>
      <label class={lbl()}>{gettext("Accounts of %{plugin}", plugin: plugin)}</label>
      <p class={hlp()}>{gettext("The agent can only act on the accounts checked here.")}</p>
      <%!-- Sent even with nothing checked, so that "none" can be told from "not shown". --%>
      <input type="hidden" name={"plugin_accounts[#{plugin}][]"} value="" />
      <div class="mt-2 flex flex-wrap gap-4">
        <%!-- Hidden under "All": boxes shown as checked there would be saved one by one when it is
              unchecked, and unchecking one of them would do nothing. --%>
        <label :for={account <- ["default" | accounts]} :if={"*" not in granted(@grants, plugin)} class="flex cursor-pointer items-center gap-2">
          <input type="checkbox" name={"plugin_accounts[#{plugin}][]"} value={account}
            checked={checked?(@grants, plugin, account)} class={checkbox_cls()} />
          <span class="font-mono">{account}</span>
        </label>
        <label class="flex cursor-pointer items-center gap-2">
          <input type="checkbox" name={"plugin_accounts[#{plugin}][]"} value="*"
            checked={"*" in granted(@grants, plugin)} class={checkbox_cls()} />
          <span>{gettext("All, including ones added later")}</span>
        </label>
      </div>
    </div>
    """
  end

  defp granted(grants, plugin), do: Accounts.granted(%{plugin_accounts: grants || %{}}, plugin)

  defp checked?(grants, plugin, account), do: account in granted(grants, plugin)
end
