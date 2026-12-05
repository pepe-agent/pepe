defmodule PepeWeb.PluginAccountsPicker do
  @moduledoc """
  Which accounts of each plugin an agent may use, as checkboxes on the agent form. Shown
  only for a plugin that has named accounts. See `Pepe.Plugins.Accounts`.
  """
  use Phoenix.Component
  use Gettext, backend: Pepe.Gettext

  import PepeWeb.DashUI

  alias Pepe.Plugins.Accounts

  @doc "The plugins that have accounts to choose from."
  def plugins do
    for %{name: name} <- Pepe.Plugins.packages(), accounts = Accounts.list(name), accounts != [], do: {name, accounts}
  end

  @doc """
  The agent's grants after a form change. Only the plugins the form showed are rewritten;
  "only the default" is what no entry means, so it is not written down.
  """
  def merge(grants, params) when is_map(params), do: Enum.reduce(params, grants || %{}, &put_checked/2)
  def merge(grants, _params), do: grants || %{}

  defp put_checked({plugin, values}, grants) do
    case Enum.reject(List.wrap(values), &(&1 == "")) do
      ["default"] -> Map.delete(grants, plugin)
      list -> Map.put(grants, plugin, if("*" in list, do: ["*"], else: list))
    end
  end

  attr :grants, :map, required: true

  def picker(assigns) do
    assigns = assign(assigns, :plugins, plugins())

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
