defmodule Pepe.Test.MetaPlugin do
  @moduledoc "Puts the `meta` plugin, which provides WhatsApp, into the test's `PEPE_HOME`."

  @source Path.expand("../../examples/plugins/meta", __DIR__)

  def install! do
    # Never into the developer's own ~/.pepe: the test has to point PEPE_HOME somewhere first.
    System.get_env("PEPE_HOME") || raise "set PEPE_HOME to a temporary directory before installing a plugin"
    {:ok, "meta", _} = Pepe.Plugins.install(@source)
    :ok
  end
end
