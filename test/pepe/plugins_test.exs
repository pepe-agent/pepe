defmodule PepePluginsTest.Thrower do
  def go, do: throw(:boom)
end

defmodule Pepe.PluginsTest do
  use ExUnit.Case, async: false

  setup do
    home = Path.join(System.tmp_dir!(), "pepe_plugins_#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(home, "plugins"))
    prev = System.get_env("PEPE_HOME")
    System.put_env("PEPE_HOME", home)

    on_exit(fn ->
      if prev, do: System.put_env("PEPE_HOME", prev), else: System.delete_env("PEPE_HOME")
      File.rm_rf(home)
    end)

    {:ok, home: home}
  end

  describe "a manifest's translations" do
    setup %{home: home} do
      dir = Path.join([home, "plugins", "acme"])
      File.mkdir_p!(dir)

      manifest = %{
        "name" => "acme",
        "description" => "Acme tools.",
        "config" => [
          %{"key" => "client_id", "label" => "Client ID", "type" => "text", "hint" => "From the Auth tab."},
          %{"key" => "region", "label" => "Region", "type" => "text"}
        ],
        "i18n" => %{
          "pt-BR" => %{
            "description" => "Ferramentas da Acme.",
            "config" => %{"client_id" => %{"label" => "ID do cliente", "hint" => "Na aba Auth."}, "region" => %{"label" => "Região"}},
            "text" => %{"connected" => "Conectado", "bye" => "Tchau"}
          },
          "pt_pt" => %{"text" => %{"connected" => "Ligado"}},
          "es" => "not a block",
          "fr" => %{"config" => "not a map", "text" => %{"connected" => ""}}
        }
      }

      File.write!(Path.join(dir, "manifest.json"), Jason.encode!(manifest))
      {:ok, manifest: manifest}
    end

    test "English, or a language the manifest does not have, shows what the manifest writes", %{manifest: manifest} do
      for locale <- ["en", "de"] do
        Pepe.Config.set_locale(locale)

        assert [%{"label" => "Client ID", "hint" => "From the Auth tab."}, %{"label" => "Region"}] = Pepe.Plugins.config_schema("acme")
        assert Pepe.Plugins.description(manifest) == "Acme tools."
        assert Pepe.Plugins.text("acme", "connected", "Connected") == "Connected"
      end
    end

    test "the fields, the description and the plugin's own texts come back in Pepe's language", %{manifest: manifest} do
      Pepe.Config.set_locale("pt_BR")

      assert [client_id, region] = Pepe.Plugins.config_schema("acme")
      assert %{"key" => "client_id", "type" => "text", "label" => "ID do cliente", "hint" => "Na aba Auth."} = client_id
      # only the label is translated: nothing else about the field changes
      assert region == %{"key" => "region", "label" => "Região", "type" => "text"}

      assert Pepe.Plugins.description(manifest) == "Ferramentas da Acme."
      assert Pepe.Plugins.text("acme", "connected", "Connected") == "Conectado"
      assert Pepe.Plugins.locale() == "pt_BR"
    end

    test "Portuguese from Portugal borrows from Brazil what it does not translate itself", %{manifest: manifest} do
      Pepe.Config.set_locale("pt_PT")

      assert Pepe.Plugins.text("acme", "connected", "Connected") == "Ligado"
      assert Pepe.Plugins.text("acme", "bye", "Bye") == "Tchau"
      assert Pepe.Plugins.description(manifest) == "Ferramentas da Acme."
      assert [%{"label" => "ID do cliente"}, _] = Pepe.Plugins.config_schema("acme")
    end

    test "a text nobody translated, an empty one, or a malformed block falls back to English", %{manifest: manifest} do
      Pepe.Config.set_locale("pt_BR")
      assert Pepe.Plugins.text("acme", "unknown", "Fallback") == "Fallback"
      assert Pepe.Plugins.text("no-such-plugin", "connected", "Connected") == "Connected"

      Pepe.Config.set_locale("es")
      assert [%{"label" => "Client ID"}, _] = Pepe.Plugins.config_schema("acme")
      assert Pepe.Plugins.description(manifest) == "Acme tools."

      Pepe.Config.set_locale("fr")
      assert [%{"label" => "Client ID"}, _] = Pepe.Plugins.config_schema("acme")
      assert Pepe.Plugins.text("acme", "connected", "Connected") == "Connected"
    end

    test "a manifest with no description or no translations is left alone" do
      assert Pepe.Plugins.description(nil) == nil
      assert Pepe.Plugins.description(%{"name" => "x"}) == nil
      assert Pepe.Plugins.description(%{"description" => "Plain.", "i18n" => []}) == "Plain."
    end
  end

  describe "put_config/2" do
    test "merges into what is saved and keeps the other keys" do
      Pepe.Config.put_plugin_config("acme", %{"client_id" => "abc", "writes" => "no"})

      assert Pepe.Plugins.put_config("acme", %{"access_token" => "tok", "writes" => "yes"}) == :ok

      assert Pepe.Config.plugin_config("acme") == %{"client_id" => "abc", "access_token" => "tok", "writes" => "yes"}
    end

    test "a nil value removes its key" do
      Pepe.Config.put_plugin_config("acme", %{"client_id" => "abc", "pending_state" => "xyz"})

      Pepe.Plugins.put_config("acme", %{"pending_state" => nil})

      assert Pepe.Config.plugin_config("acme") == %{"client_id" => "abc"}
    end

    test "stores an environment reference as written" do
      Pepe.Plugins.put_config("acme", %{"client_secret" => "${ACME_SECRET}"})

      assert Pepe.Config.plugin_config("acme")["client_secret"] == "${ACME_SECRET}"
    end
  end

  describe "safe_call/3" do
    test "returns {:ok, result} for a clean call" do
      assert Pepe.Plugins.safe_call(String, :upcase, ["hi"]) == {:ok, "HI"}
    end

    test "returns :error, logged, for a raise" do
      assert Pepe.Plugins.safe_call(String, :to_integer, ["not a number"]) == :error
    end

    test "returns :error for a throw/exit, not a crash" do
      mod = PepePluginsTest.Thrower
      assert Pepe.Plugins.safe_call(mod, :go, []) == :error
    end
  end

  describe "compile timeout" do
    test "a plugin that hangs at compile time is skipped rather than freezing the caller", %{home: home} do
      path = Path.join([home, "plugins", "hangs.exs"])

      File.write!(path, """
      Process.sleep(:infinity)

      defmodule PepePluginsTest.Hangs do
        def name, do: "hangs"
      end
      """)

      {elapsed, mods} = :timer.tc(fn -> Pepe.Plugins.implementing([{:name, 0}]) end)

      refute PepePluginsTest.Hangs in mods
      # Bounded by the compile timeout (5s), not left hanging indefinitely.
      assert elapsed < 6_000_000

      # Cached: a second call within the same mtime doesn't pay the timeout again.
      {elapsed2, _mods} = :timer.tc(fn -> Pepe.Plugins.implementing([{:name, 0}]) end)
      assert elapsed2 < 1_000_000
    end

    test "a plugin that crashes at compile time is skipped, not fatal to others", %{home: home} do
      File.write!(Path.join([home, "plugins", "crashes.exs"]), """
      raise "boom at compile time"
      """)

      File.write!(Path.join([home, "plugins", "fine.exs"]), """
      defmodule PepePluginsTest.Fine do
        def name, do: "fine"
      end
      """)

      mods = Pepe.Plugins.implementing([{:name, 0}])
      assert PepePluginsTest.Fine in mods
    end

    test "still loads a plugin when Pepe.Plugins.TaskSupervisor isn't running - the lightweight CLI-command case", %{
      home: home
    } do
      # Mix.Tasks.Pepe.with_config/1 (agent add, plugin route enable, ...) never starts
      # Pepe.Application at all, so this supervisor genuinely doesn't exist for those
      # commands - found live, running `mix pepe agent add`/`plugin route enable`
      # against a real install with a plugin present: it crashed outright with a
      # GenServer.call on a nonexistent process. compile_with_timeout/1 must fall back to
      # a synchronous compile (no hang-protection, but no crash either) rather than
      # assume the supervisor is always there.
      File.write!(Path.join([home, "plugins", "no_sup.exs"]), """
      defmodule PepePluginsTest.NoSup do
        def name, do: "no_sup"
      end
      """)

      pid = Process.whereis(Pepe.Plugins.TaskSupervisor)
      assert is_pid(pid)
      Supervisor.terminate_child(Pepe.Supervisor, Pepe.Plugins.TaskSupervisor)
      refute Process.whereis(Pepe.Plugins.TaskSupervisor)

      on_exit(fn -> Supervisor.restart_child(Pepe.Supervisor, Pepe.Plugins.TaskSupervisor) end)

      mods = Pepe.Plugins.implementing([{:name, 0}])
      assert PepePluginsTest.NoSup in mods
    end

    test "a plugin that hangs is still bounded by the timeout when Pepe.Plugins.TaskSupervisor isn't running", %{
      home: home
    } do
      # The fallback used to lose hang-protection entirely (a bare synchronous compile)
      # - fixed to spin up its own ephemeral, throwaway Task.Supervisor for the one call
      # instead, so a hung plugin here still times out in ~5s rather than hanging
      # whatever's calling Pepe.Plugins.implementing/1 forever.
      File.write!(Path.join([home, "plugins", "hangs_no_sup.exs"]), """
      Process.sleep(:infinity)

      defmodule PepePluginsTest.HangsNoSup do
        def name, do: "hangs_no_sup"
      end
      """)

      Supervisor.terminate_child(Pepe.Supervisor, Pepe.Plugins.TaskSupervisor)
      on_exit(fn -> Supervisor.restart_child(Pepe.Supervisor, Pepe.Plugins.TaskSupervisor) end)

      {elapsed, mods} = :timer.tc(fn -> Pepe.Plugins.implementing([{:name, 0}]) end)

      refute PepePluginsTest.HangsNoSup in mods
      assert elapsed < 6_000_000
    end

    test "a plugin that throws/exits at compile time doesn't crash the synchronous fallback path", %{home: home} do
      # Normally a throw/exit at a plugin's own top level is caught by
      # compile_with_timeout_supervised/1's Task boundary regardless of whether compile/1
      # itself catches it. The synchronous fallback (no Task, no supervisor) calls
      # straight into compile/1, so it needs its own catch - without one, this exact
      # plugin would crash the calling CLI command outright.
      File.write!(Path.join([home, "plugins", "throws.exs"]), """
      throw(:boom_at_top_level)
      """)

      Supervisor.terminate_child(Pepe.Supervisor, Pepe.Plugins.TaskSupervisor)
      on_exit(fn -> Supervisor.restart_child(Pepe.Supervisor, Pepe.Plugins.TaskSupervisor) end)

      assert Pepe.Plugins.implementing([{:name, 0}]) == []
    end
  end
end
