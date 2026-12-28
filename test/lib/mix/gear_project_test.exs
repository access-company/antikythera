# Copyright(c) 2015-2026 ACCESS CO., LTD. All rights reserved.

defmodule Antikythera.GearProjectTest do
  use ExUnit.Case

  alias Antikythera.GearProject

  @allowed_app :antikythera_gear_project_test_allowed
  @other_app :antikythera_gear_project_test_other
  @instance_configs [antikythera: [gear_overridable_config_apps: [@allowed_app]]]

  setup do
    on_exit(fn ->
      Application.delete_env(@allowed_app, :key, persistent: true)
      Application.delete_env(@other_app, :key, persistent: true)
    end)
  end

  describe "load_gear_local_mix_config_file!/3" do
    @describetag :tmp_dir

    defp write_gear_config!(tmp_dir, content) do
      path = Path.join(tmp_dir, "gear_config.exs")
      File.write!(path, content)
      path
    end

    test "should apply configurations of allowed apps", %{tmp_dir: tmp_dir} do
      path =
        write_gear_config!(tmp_dir, """
        import Config
        config #{inspect(@allowed_app)}, key: :value
        """)

      assert GearProject.load_gear_local_mix_config_file!(@instance_configs, path, :dev) == :ok
      assert Application.get_env(@allowed_app, :key) == :value
    end

    test "should evaluate the file with the given env", %{tmp_dir: tmp_dir} do
      path =
        write_gear_config!(tmp_dir, """
        import Config
        config #{inspect(@allowed_app)}, key: config_env()
        """)

      assert GearProject.load_gear_local_mix_config_file!(@instance_configs, path, :prod) == :ok
      assert Application.get_env(@allowed_app, :key) == :prod
    end

    test "should deep-merge configurations into those of the instance", %{tmp_dir: tmp_dir} do
      path =
        write_gear_config!(tmp_dir, """
        import Config
        config #{inspect(@allowed_app)}, key: [b: 2]
        """)

      instance_configs = [{@allowed_app, [key: [a: 1]]} | @instance_configs]
      assert GearProject.load_gear_local_mix_config_file!(instance_configs, path, :dev) == :ok
      assert Application.get_env(@allowed_app, :key) == [a: 1, b: 2]
    end

    defp assert_exit_with_error(instance_configs, path, message_pattern) do
      stderr =
        ExUnit.CaptureIO.capture_io(:stderr, fn ->
          assert catch_exit(
                   GearProject.load_gear_local_mix_config_file!(instance_configs, path, :dev)
                 ) ==
                   {:shutdown, 1}
        end)

      assert stderr =~ message_pattern
    end

    test "should exit if the file configures an app which is not allowed", %{tmp_dir: tmp_dir} do
      path =
        write_gear_config!(tmp_dir, """
        import Config
        config #{inspect(@allowed_app)}, key: :value
        config #{inspect(@other_app)}, key: :value
        """)

      assert_exit_with_error(@instance_configs, path, "may only configure")
      assert Application.get_env(@allowed_app, :key) == nil
      assert Application.get_env(@other_app, :key) == nil
    end

    test "should exit if the file cannot be evaluated", %{tmp_dir: tmp_dir} do
      path = write_gear_config!(tmp_dir, "import Config\nconfig(")
      assert_exit_with_error(@instance_configs, path, "Invalid #{path}")
    end

    test "should not read the file if the instance allows no app", %{tmp_dir: tmp_dir} do
      path =
        write_gear_config!(tmp_dir, """
        import Config
        config #{inspect(@other_app)}, key: :value
        """)

      for instance_configs <- [[], [antikythera: [gear_overridable_config_apps: []]]] do
        assert GearProject.load_gear_local_mix_config_file!(instance_configs, path, :dev) == :ok
      end

      assert Application.get_env(@other_app, :key) == nil
    end

    test "should do nothing if the file does not exist", %{tmp_dir: tmp_dir} do
      path = Path.join(tmp_dir, "gear_config.exs")
      assert GearProject.load_gear_local_mix_config_file!(@instance_configs, path, :dev) == :ok
      assert Application.get_env(@allowed_app, :key) == nil
    end
  end
end
