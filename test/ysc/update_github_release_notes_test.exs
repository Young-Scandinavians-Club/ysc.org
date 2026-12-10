defmodule Ysc.UpdateGithubReleaseNotesTest do
  @moduledoc """
  Guards GitHub Releases API retries after a 500 on PATCH.

  v2.71.0 Deploy Production (run 48599078461 / job 149346840564) generated
  notes via OpenRouter, then failed in
  `bash etc/scripts/update_github_release_notes.sh`:

      Updating GitHub release for v2.71.0...
      curl: (22) The requested URL returned error: 500

  Tests on the same commit passed (run 48599069338 / job 149344310186,
  9m34s). OpenRouter already retries 429/5xx; the GitHub PATCH/POST used
  `curl -f` with no retry.
  """
  use ExUnit.Case, async: true

  @script Path.expand(
            "../../etc/scripts/update_github_release_notes.sh",
            __DIR__
          )
  @ci_workflow Path.expand("../../.github/workflows/ci.yml", __DIR__)
  @prod_workflow Path.expand(
                   "../../.github/workflows/fly-deploy-prod.yml",
                   __DIR__
                 )

  test "CI and prod deploy still run update_github_release_notes.sh" do
    ci = File.read!(@ci_workflow)
    prod = File.read!(@prod_workflow)

    assert ci =~ "update_github_release_notes.sh --self-test"
    assert prod =~ "bash etc/scripts/update_github_release_notes.sh"
  end

  test "script retries GitHub release PATCH/POST instead of curl -f" do
    script = File.read!(@script)

    refute script =~ ~r/curl -fsS -X PATCH/,
           "curl -f on PATCH fails the job on a GitHub 500 with no retry"

    refute script =~ ~r/curl -fsS -X POST/,
           "curl -f on POST fails the job on a GitHub 500 with no retry"

    assert script =~ "GITHUB_RELEASE_ATTEMPTS"
    assert script =~ "github_http_expected"
    assert script =~ "retrying in"
  end

  test "update_github_release_notes.sh --self-test" do
    {output, status} =
      System.cmd(@script, ["--self-test"], stderr_to_stdout: true)

    assert status == 0, output
    assert output =~ "self-test passed"
  end
end
