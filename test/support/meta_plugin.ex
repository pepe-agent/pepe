defmodule Pepe.Test.MetaPlugin do
  @moduledoc "Puts the `meta` plugin, which provides WhatsApp, into the test's `PEPE_HOME`."

  @source Path.expand("../../examples/plugins/meta", __DIR__)

  def install! do
    {:ok, "meta", _} = Pepe.Plugins.install(@source)
    :ok
  end
end
