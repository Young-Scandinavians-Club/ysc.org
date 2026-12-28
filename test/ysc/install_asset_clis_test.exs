defmodule Ysc.InstallAssetClisTest do
  @moduledoc """
  Guards the Docker pre-install of Tailwind and esbuild CLIs.

  Deploy app sandbox and Deploy query console sandbox on main `6da17e8a`
  (run 52219580563 / jobs 161489582470 and 161489582330) failed in
  `mix assets.deploy` while the Mix tailwind wrapper downloaded the CLI:

      TLS :client ... Fatal - Handshake Failure
      {:bad_cert, :max_path_length_reached}

  tailwind 0.5.2 and esbuild 0.10.1 hardcode TLS `depth: 2` in httpc.
  GitHub and npm Let's Encrypt Generation Y chains are deeper than 2.
  Tests on the same commit passed. We curl/npm-install the binaries into
  `_build` so the Mix wrappers skip the httpc download. We do not set
  `config :tailwind, :path` or `config :esbuild, :path`.

  #2142 then failed on main `9935d710` (run 52242837923 / job 161563218816):
  the query console builder called `bash install_asset_clis.sh` on Alpine
  without installing bash (`/bin/sh: bash: not found`, exit 127).
  """
  use ExUnit.Case, async: true

  @script Path.expand("../../etc/scripts/install_asset_clis.sh", __DIR__)
  @qc_script Path.expand("../../query_console/install_asset_clis.sh", __DIR__)
  @dockerfile Path.expand("../../etc/docker/Dockerfile", __DIR__)
  @qc_dockerfile Path.expand("../../query_console/Dockerfile", __DIR__)
  @dockerignore Path.expand("../../.dockerignore", __DIR__)
  @ci_workflow Path.expand("../../.github/workflows/ci.yml", __DIR__)
  @config Path.expand("../../config/config.exs", __DIR__)
  @qc_config Path.expand("../../query_console/config/config.exs", __DIR__)
  @tailwind Path.expand("../../deps/tailwind/lib/tailwind.ex", __DIR__)
  @esbuild_registry Path.expand(
                      "../../deps/esbuild/lib/esbuild/npm_registry.ex",
                      __DIR__
                    )

  test "query_console copy stays byte-identical to the canonical script" do
    assert File.read!(@script) == File.read!(@qc_script)
  end

  test "prod image pre-installs Tailwind and esbuild before mix assets.deploy" do
    dockerfile = File.read!(@dockerfile)
    {tailwind, esbuild} = versions_from_config!(@config)

    assert dockerfile =~ ~r/^    curl \\$/m
    assert dockerfile =~ "install_asset_clis.sh"

    assert dockerfile =~
             "bash etc/scripts/install_asset_clis.sh --tailwind #{tailwind} --esbuild #{esbuild}"

    assert index_of(
             dockerfile,
             "RUN bash etc/scripts/install_asset_clis.sh --tailwind"
           ) <
             index_of(dockerfile, "&& mix assets.deploy")
  end

  test "query console image pre-installs Tailwind and esbuild before mix assets.deploy" do
    dockerfile = File.read!(@qc_dockerfile)
    {tailwind, esbuild} = versions_from_config!(@qc_config)
    builder = builder_stage(dockerfile)

    assert dockerfile =~ "COPY install_asset_clis.sh install_asset_clis.sh"

    assert dockerfile =~
             "bash install_asset_clis.sh --tailwind #{tailwind} --esbuild #{esbuild}"

    assert index_of(dockerfile, "RUN bash install_asset_clis.sh --tailwind") <
             index_of(dockerfile, "RUN mix assets.deploy")

    # hexpm/elixir-*-alpine has no bash. Main 9935d710 (#2142) called
    # `RUN bash install_asset_clis.sh` after `apk add ... curl` only.
    # Deploy query console sandbox job 161563218816: `/bin/sh: bash: not found`.
    apk_add = builder_apk_add_line!(builder)

    assert apk_add =~ ~r/\bbash\b/,
           "builder apk add must install bash: #{apk_add}"

    assert index_of(builder, apk_add) <
             index_of(builder, "RUN bash install_asset_clis.sh --tailwind")
  end

  test "prod Docker context re-includes the install script" do
    dockerignore = File.read!(@dockerignore)
    dockerfile = File.read!(@dockerfile)

    copied_etc_paths =
      dockerfile
      |> String.split("\n")
      |> Enum.filter(&String.starts_with?(&1, "COPY "))
      |> Enum.reject(&String.contains?(&1, "--from="))
      |> Enum.map(fn line ->
        line
        |> String.split()
        |> Enum.drop(1)
        |> Enum.find(&String.starts_with?(&1, "etc/"))
      end)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    assert "etc/scripts/install_asset_clis.sh" in copied_etc_paths

    for path <- copied_etc_paths do
      assert File.exists?(Path.expand("../../#{path}", __DIR__)),
             "Dockerfile COPY source #{path} does not exist"

      assert dockerignore =~ "!#{path}",
             ".dockerignore excludes etc/ but does not re-include #{path}"
    end
  end

  test "CI runs the install_asset_clis self-test" do
    ci = File.read!(@ci_workflow)
    assert ci =~ "install_asset_clis.sh --self-test"
  end

  test "install_asset_clis.sh --self-test" do
    {output, status} =
      System.cmd(@script, ["--self-test"], stderr_to_stdout: true)

    assert status == 0, output
    assert output =~ "self-test passed"
  end

  test "print-plan matches Mix wrapper Alpine musl paths" do
    {tailwind, esbuild} = versions_from_config!(@config)

    {output, status} =
      System.cmd(
        @script,
        ["--tailwind", tailwind, "--esbuild", esbuild, "--print-plan"],
        env:
          Map.merge(System.get_env(), %{
            "INSTALL_ASSET_CLIS_UNAME_M" => "x86_64",
            "INSTALL_ASSET_CLIS_ALPINE" => "1"
          }),
        stderr_to_stdout: true
      )

    assert status == 0, output

    assert output =~
             "tailwind_url=https://github.com/tailwindlabs/tailwindcss/releases/download/v#{tailwind}/tailwindcss-linux-x64-musl"

    assert output =~ "tailwind_dest=_build/tailwind-linux-x64-musl-#{tailwind}"
    assert output =~ "esbuild_pkg=@esbuild/linux-x64@#{esbuild}"
    assert output =~ "esbuild_dest=_build/esbuild-linux-x64"
  end

  test "Mix wrappers still hardcode TLS depth 2 which this workaround avoids" do
    tailwind = File.read!(@tailwind)
    esbuild = File.read!(@esbuild_registry)

    assert tailwind =~ "depth: 2"
    assert esbuild =~ "depth: 2"
  end

  defp versions_from_config!(path) do
    config = File.read!(path)
    tailwind = config_version!(config, :tailwind)
    esbuild = config_version!(config, :esbuild)
    {tailwind, esbuild}
  end

  defp config_version!(config, app) do
    regex = ~r/config :#{app},\n\s+version: "([^"]+)"/

    case Regex.run(regex, config) do
      [_, version] -> version
      _ -> flunk("could not read config :#{app} version from config")
    end
  end

  defp index_of(text, snippet) do
    case :binary.match(text, snippet) do
      {index, _} -> index
      :nomatch -> flunk("expected #{inspect(snippet)} in dockerfile")
    end
  end

  defp builder_stage(dockerfile) do
    case String.split(dockerfile, "FROM ${RUNNER_IMAGE}", parts: 2) do
      [builder, _runner] ->
        builder

      _ ->
        flunk(
          "expected query console Dockerfile to split builder/runner at FROM ${RUNNER_IMAGE}"
        )
    end
  end

  defp builder_apk_add_line!(builder) do
    line =
      builder
      |> String.split("\n")
      |> Enum.find(&String.starts_with?(&1, "RUN apk add"))

    if is_nil(line) do
      flunk("expected builder stage to RUN apk add")
    else
      line
    end
  end
end
