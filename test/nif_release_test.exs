# Run without bootstrapping package dependencies:
# elixir test/nif_release_test.exs
ExUnit.start()

defmodule NifReleaseTest do
  # Drives bin/nif-release.sh against a scratch monorepo with stub `gh`, `mix`
  # and build scripts, so no release, tag or publish can happen. One test
  # queries the real GitHub repo for a version that does not exist.
  use ExUnit.Case, async: false

  @root Path.expand("..", __DIR__)
  @script Path.join(@root, "bin/nif-release.sh")
  @precompiled Path.join(@root, "packages/onchain/lib/onchain/precompiled.ex")
  @packages %{
    "onchain" => %{version: "0.18.0", natives: [{"onchain_abi", "Onchain.ABI.Native"}], env: "ONCHAIN_BUILD"},
    "onchain_evm" => %{
      version: "0.9.0",
      natives: [{"onchain_evm", "Onchain.EVM"}, {"onchain_solidity", "Onchain.Solidity"}],
      env: "ONCHAIN_EVM_BUILD"
    },
    "onchain_tempo" => %{
      version: "0.14.0",
      natives: [{"onchain_tempo", "Onchain.Tempo.Native"}],
      env: "ONCHAIN_TEMPO_BUILD"
    }
  }

  setup do
    unique =
      "#{System.pid()}_#{System.unique_integer([:positive])}_#{Base.encode16(:crypto.strong_rand_bytes(4), case: :lower)}"

    # The space makes every printed path need shell quoting.
    tmp = Path.join(System.tmp_dir!(), "nif release_#{unique}")
    on_exit(fn -> File.rm_rf!(tmp) end)
    {:ok, fx: fixture(tmp)}
  end

  # spec-tags: DIST-16
  describe "prep" do
    for pkg <- ["onchain", "onchain_evm", "onchain_tempo"] do
      @pkg pkg

      test "#{pkg} builds into an empty dir and prints a matching gh release create", %{fx: fx} do
        %{version: ver} = @packages[@pkg]
        sha = git!(fx, ["rev-parse", "HEAD"])
        tag = "#{@pkg}-v#{ver}"

        {out, 0} = run(fx, ["prep", @pkg], %{"FAKE_HEX" => "0.0.1"})

        out_dir = Path.join(fx.stack, "packages/#{@pkg}/artifacts/precompiled/#{tag}-#{String.slice(sha, 0, 12)}")
        assert File.read!(Path.join(fx.tmp, "build.log")) =~ "OUT_DIR=#{out_dir} entries=0 "

        assert out =~ "gh release create #{tag} \\\n"
        assert out =~ "--repo ZenHive/onchain-stack --target #{sha}"
        assert out =~ "--title #{shell_quote("#{@pkg} #{ver}")}"
        assert out =~ "--notes "

        printed = Regex.scan(~r/^    (.+\.so\.tar\.gz) \\$/m, out, capture: :all_but_first) |> List.flatten()
        assert printed == Enum.map(expected_assets(@pkg, ver), &shell_quote(Path.join(out_dir, &1)))
      end
    end

    test "refuses a dirty tree before building", %{fx: fx} do
      File.write!(Path.join(fx.stack, "stray.txt"), "")
      {out, 1} = run(fx, ["prep", "onchain"], %{"FAKE_HEX" => "0.0.1"})
      assert out =~ "working tree is dirty"
      refute File.exists?(Path.join(fx.tmp, "build.log"))
    end

    test "refuses an unpushed HEAD", %{fx: fx} do
      git!(fx, ["commit", "--allow-empty", "-qm", "local only"])
      {out, 1} = run(fx, ["prep", "onchain"], %{"FAKE_HEX" => "0.0.1"})
      assert out =~ "is not on any origin branch"
      refute File.exists?(Path.join(fx.tmp, "build.log"))
    end

    test "refuses a version already on Hex, or behind it", %{fx: fx} do
      for hex <- ["0.18.0", "0.19.0"] do
        {out, 1} = run(fx, ["prep", "onchain"], %{"FAKE_HEX" => hex})
        assert out =~ "@version 0.18.0 is not ahead of Hex (#{hex})"
      end

      refute File.exists?(Path.join(fx.tmp, "build.log"))
    end

    test "compares @version with every Hex release as SemVer", %{fx: fx} do
      cases = [
        {"0.10.0", "0.9.0", :ahead, "0.9.0"},
        {"0.10.0-rc.1", "0.9.0", :ahead, "0.9.0"},
        {"0.10.0", "0.10.0-rc.1", :ahead, "0.10.0-rc.1"},
        {"0.10.0-rc.1", "0.10.0", :behind, "0.10.0"},
        {"0.10.0-rc.1", "0.10.0-rc.2 0.9.0", :behind, "0.10.0-rc.2"},
        {"0.9.5", "0.9.1 0.10.0", :behind, "0.10.0"},
        {"0.10.0-rc.3", "0.10.0 0.10.0-rc.2", :behind, "0.10.0"}
      ]

      for {local, hex, expect, top} <- cases do
        set_version(fx, "onchain", local)
        git!(fx, ["clean", "-qfdx"])
        {out, code} = run(fx, ["prep", "onchain"], %{"FAKE_HEX" => hex})

        case expect do
          :ahead -> assert {code, out =~ "@version #{local} is ahead of Hex (#{top})"} == {0, true}, out
          :behind -> assert {code, out =~ "@version #{local} is not ahead of Hex (#{top})"} == {1, true}, out
        end
      end
    end

    test "treats a package Hex does not know as unpublished", %{fx: fx} do
      {out, 0} = run(fx, ["prep", "onchain"])
      assert out =~ "@version 0.18.0 (not on Hex yet)"
    end

    test "aborts when the Hex query fails or cannot be parsed", %{fx: fx} do
      {out, 1} = run(fx, ["prep", "onchain"], %{"FAKE_HEX" => "FAIL"})
      assert out =~ "mix hex.info onchain failed (exit 1)"
      assert out =~ "nxdomain"

      {out, 1} = run(fx, ["prep", "onchain"], %{"FAKE_HEX" => "GARBAGE"})
      assert out =~ "could not parse any release from mix hex.info onchain"

      refute File.exists?(Path.join(fx.tmp, "build.log"))
    end

    test "a deleted remote branch does not count as pushed", %{fx: fx} do
      git!(fx, ["checkout", "-qb", "feature"])
      git!(fx, ["commit", "--allow-empty", "-qm", "feature only"])
      git!(fx, ["push", "-q", "origin", "feature"])
      {_, 0} = System.cmd("git", ["--git-dir", fx.origin, "branch", "-qD", "feature"])

      {out, 1} = run(fx, ["prep", "onchain"], %{"FAKE_HEX" => "0.0.1"})
      assert out =~ "is not on any origin branch"
      refute File.exists?(Path.join(fx.tmp, "build.log"))
    end

    test "builds this package even when build variables are inherited", %{fx: fx} do
      env = %{
        "FAKE_HEX" => "0.0.1",
        "ONCHAIN_PACKAGE_ROOT" => "/elsewhere/onchain",
        "ONCHAIN_CRATES" => "onchain_evm",
        "GLIBC_VERSION" => "2.99",
        "NIF_VERSION" => "9.9"
      }

      {_, 0} = run(fx, ["prep", "onchain"], env)

      assert File.read!(Path.join(fx.tmp, "build.log")) =~
               "root=#{Path.join(fx.stack, "packages/onchain")} crates=unset glibc=unset nif=unset"
    end

    test "refuses when the build misses a target", %{fx: fx} do
      {out, 1} =
        run(fx, ["prep", "onchain"], %{"FAKE_HEX" => "0.0.1", "FAKE_BUILD_DROP" => "x86_64-unknown-linux-musl"})

      assert out =~ "built artifacts do not match Onchain.Precompiled"
      refute out =~ "gh release create"
    end
  end

  # spec-tags: DIST-16
  describe "finish" do
    test "fails loudly when the release does not exist", %{fx: fx} do
      {out, 1} = run(fx, ["finish", "onchain"])
      assert out =~ "GitHub release onchain-v0.18.0 not found on ZenHive/onchain-stack"
      refute File.exists?(Path.join(fx.tmp, "mix.log"))
    end

    test "fails loudly when the release lacks an asset", %{fx: fx} do
      [dropped | kept] = expected_assets("onchain_evm", "0.9.0")
      File.write!(Path.join(fx.gh, "onchain_evm-v0.9.0"), Enum.join(kept, "\n") <> "\n")

      {out, 1} = run(fx, ["finish", "onchain_evm"])
      assert out =~ "release onchain_evm-v0.9.0 lacks expected assets:\n#{dropped}"
      refute File.exists?(Path.join(fx.tmp, "mix.log"))
    end

    for pkg <- ["onchain", "onchain_evm", "onchain_tempo"] do
      @pkg pkg

      test "#{pkg} writes checksums for every target and prints commit + publish", %{fx: fx} do
        %{version: ver, natives: natives, env: env} = @packages[@pkg]
        File.write!(Path.join(fx.gh, "#{@pkg}-v#{ver}"), Enum.join(expected_assets(@pkg, ver), "\n") <> "\n")

        {out, 0} = run(fx, ["finish", @pkg], %{"ONCHAIN_PUBLISH" => "1"})

        log = File.read!(Path.join(fx.tmp, "mix.log"))

        for {crate, module} <- natives do
          assert log =~ "rustler_precompiled.download #{module} --all --print publish= #{env}=1"
          checksums = File.read!(Path.join(fx.stack, "packages/#{@pkg}/checksum-Elixir.#{module}.exs"))

          for asset <- expected_assets(@pkg, ver), String.starts_with?(asset, "lib#{crate}-") do
            assert checksums =~ ~s|"#{asset}" => "sha256:|
          end
        end

        files = Enum.map_join(natives, " ", fn {_, m} -> "packages/#{@pkg}/checksum-Elixir.#{m}.exs" end)
        stack = shell_quote(fx.stack)
        assert out =~ "cd #{stack} && git add #{files}"
        msg = shell_quote("#{@pkg}: #{ver} precompiled NIF checksums")
        assert out =~ "git commit -m #{msg} -- #{files} && git push"
        assert out =~ "ONCHAIN_STACK_DIR=#{stack} #{stack}/bin/publish-prep.sh check #{@pkg}"
        assert out =~ "cd #{stack}/packages/#{@pkg} \\\n"
        assert out =~ "ONCHAIN_PUBLISH=1 mix hex.publish"
      end
    end

    test "reports a gh auth or network failure distinctly from a missing release", %{fx: fx} do
      {out, 1} = run(fx, ["finish", "onchain"], %{"FAKE_GH_AUTH_FAIL" => "1"})
      assert out =~ "gh could not query release onchain-v0.18.0 on ZenHive/onchain-stack (auth or network?)"
      assert out =~ "gh auth login"
      refute out =~ "not found"
      refute File.exists?(Path.join(fx.tmp, "mix.log"))
    end

    test "fails when the checksum file misses a target", %{fx: fx} do
      File.write!(Path.join(fx.gh, "onchain-v0.18.0"), Enum.join(expected_assets("onchain", "0.18.0"), "\n") <> "\n")
      {out, 1} = run(fx, ["finish", "onchain"], %{"FAKE_CHECKSUM_DROP" => "aarch64-apple-darwin"})

      assert out =~
               "checksum-Elixir.Onchain.ABI.Native.exs lacks a checksum for libonchain_abi-v0.18.0-nif-2.15-aarch64-apple-darwin"
    end

    test "fails on a nonexistent version against the real GitHub repo", %{fx: fx} do
      gh = System.find_executable("gh") || flunk("gh CLI not on PATH; install it and run `gh auth login`")
      path = Path.dirname(gh) <> ":" <> System.get_env("PATH")
      write_package(fx.stack, "onchain", "0.0.0-nonexistent")

      {out, 1} =
        System.cmd("bash", [@script, "finish", "onchain"],
          env: [{"ONCHAIN_STACK_DIR", fx.stack}, {"PATH", path}],
          stderr_to_stdout: true
        )

      assert out =~ "GitHub release onchain-v0.0.0-nonexistent not found on ZenHive/onchain-stack"
    end
  end

  # spec-tags: DIST-16
  test "the script only prints release, tag and publish commands, never runs them" do
    forbidden = ~r/gh release (create|upload)|git tag|git push --tags|mix hex\.publish/

    offending =
      @script
      |> File.read!()
      |> String.split("\n")
      |> Enum.filter(&(&1 =~ forbidden))
      |> Enum.reject(&(String.trim_leading(&1) =~ ~r/^(#|printf )/))

    assert offending == []
  end

  # spec-tags: DIST-16
  test "no stub ever saw a create, upload or tag", %{fx: fx} do
    File.write!(Path.join(fx.gh, "onchain-v0.18.0"), Enum.join(expected_assets("onchain", "0.18.0"), "\n") <> "\n")
    {_, 0} = run(fx, ["prep", "onchain"], %{"FAKE_HEX" => "0.0.1"})
    git!(fx, ["clean", "-qfdx"])
    {_, 0} = run(fx, ["finish", "onchain"])

    assert File.read!(Path.join(fx.tmp, "gh.log")) =~ "release view onchain-v0.18.0"
    refute File.read!(Path.join(fx.tmp, "gh.log")) =~ ~r/create|upload/
    refute File.read!(Path.join(fx.tmp, "mix.log")) =~ "hex.publish"
    assert git!(fx, ["tag"]) == ""
  end

  defp expected_assets(pkg, ver) do
    {targets, nifs} = precompiled_lists()

    for nif <- nifs, {crate, _} <- @packages[pkg].natives, target <- targets do
      "lib#{crate}-v#{ver}-nif-#{nif}-#{target}.so.tar.gz"
    end
    |> Enum.sort()
  end

  # Reads @targets / @nif_versions from the Onchain.Precompiled source AST,
  # independently of the script's own awk parsing.
  defp precompiled_lists do
    {_, attrs} =
      @precompiled
      |> File.read!()
      |> Code.string_to_quoted!()
      |> Macro.prewalk(%{}, fn
        {:@, _, [{name, _, [{:sigil_w, _, [{:<<>>, _, [words]}, _]}]}]} = node, acc ->
          {node, Map.put(acc, name, String.split(words))}

        node, acc ->
          {node, acc}
      end)

    {Map.fetch!(attrs, :targets), Map.fetch!(attrs, :nif_versions)}
  end

  defp run(fx, args, env \\ %{}) do
    env =
      %{
        "ONCHAIN_STACK_DIR" => fx.stack,
        "PATH" => fx.bin <> ":" <> System.get_env("PATH"),
        "FAKE_LOG_DIR" => fx.tmp,
        "FAKE_GH_DIR" => fx.gh
      }
      |> Map.merge(env)

    System.cmd("bash", [@script | args], env: Enum.to_list(env), stderr_to_stdout: true)
  end

  defp git!(fx, args) do
    {out, 0} = System.cmd("git", args, cd: fx.stack, stderr_to_stdout: true)
    String.trim(out)
  end

  defp shell_quote(s), do: String.replace(s, " ", "\\ ")

  defp set_version(fx, pkg, ver) do
    write_package(fx.stack, pkg, ver)
    git!(fx, ["commit", "--allow-empty", "-qam", "version #{ver}"])
    git!(fx, ["push", "-q", "origin", "main"])
  end

  defp fixture(tmp) do
    fx = %{
      tmp: tmp,
      stack: Path.join(tmp, "stack"),
      bin: Path.join(tmp, "bin"),
      gh: Path.join(tmp, "gh"),
      origin: Path.join(tmp, "origin.git")
    }

    Enum.each([fx.stack, fx.bin, fx.gh], &File.mkdir_p!/1)

    lib = Path.join(fx.stack, "packages/onchain/lib/onchain")
    File.mkdir_p!(lib)
    File.cp!(@precompiled, Path.join(lib, "precompiled.ex"))
    File.write!(Path.join(fx.stack, ".gitignore"), "artifacts/\n")

    for {pkg, %{version: ver}} <- @packages do
      write_package(fx.stack, pkg, ver)
      script(Path.join(fx.stack, "packages/#{pkg}/scripts/build-precompiled.sh"), build_stub(pkg))
    end

    script(Path.join(fx.bin, "mix"), mix_stub())
    script(Path.join(fx.bin, "gh"), gh_stub())

    {_, 0} = System.cmd("git", ["init", "-q", "--bare", fx.origin])

    for args <- [
          ["init", "-q", "-b", "main"],
          ["-c", "user.name=t", "-c", "user.email=t@t", "add", "."],
          ["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "fixture"],
          ["config", "user.name", "t"],
          ["config", "user.email", "t@t"],
          ["remote", "add", "origin", fx.origin],
          ["push", "-q", "origin", "main"]
        ] do
      git!(fx, args)
    end

    fx
  end

  defp write_package(stack, pkg, ver) do
    dir = Path.join(stack, "packages/#{pkg}")
    File.mkdir_p!(dir)
    File.write!(Path.join(dir, "mix.exs"), "defmodule Fixture.MixProject do\n  @version \"#{ver}\"\nend\n")
  end

  defp script(path, body) do
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, "#!/usr/bin/env bash\nset -euo pipefail\n" <> body)
    File.chmod!(path, 0o755)
  end

  # Writes the expected asset names for the version in its own package's
  # mix.exs and logs the environment variables the real build script reads.
  defp build_stub(pkg) do
    names = expected_assets(pkg, "@VER@") |> Enum.join(" ")

    """
    echo "OUT_DIR=$OUT_DIR entries=$(ls -A "$OUT_DIR" | wc -l | tr -d ' ')" \\
      "root=${ONCHAIN_PACKAGE_ROOT:-unset} crates=${ONCHAIN_CRATES:-unset}" \\
      "glibc=${GLIBC_VERSION:-unset} nif=${NIF_VERSION:-unset}" >> "$FAKE_LOG_DIR/build.log"
    ver="$(awk -F'"' '/^  @version / { print $2; exit }' "$(dirname "$0")/../mix.exs")"
    for n in #{names}; do
      n="${n//@VER@/$ver}"
      case "$n" in *"${FAKE_BUILD_DROP:-none}"*) continue ;; esac
      : > "$OUT_DIR/$n"
    done
    """
  end

  # hex.info answers like Hex: "No package" (exit 2) when FAKE_HEX is unset, a
  # failed request for FAIL, an unparseable block for GARBAGE, otherwise one
  # "Recent releases" line per space-separated FAKE_HEX version;
  # rustler_precompiled.download writes a checksum file for that module's crate
  # from the release assets the gh stub serves.
  defp mix_stub do
    """
    vars=""
    for v in ONCHAIN_BUILD ONCHAIN_EVM_BUILD ONCHAIN_TEMPO_BUILD; do
      if [ -n "${!v:-}" ]; then vars="$vars $v=${!v}"; fi
    done
    echo "$* publish=${ONCHAIN_PUBLISH:-}$vars" >> "$FAKE_LOG_DIR/mix.log"
    case "$1" in
      hex.info)
        case "${FAKE_HEX:-}" in
          "") echo "No package with name $2"; exit 2 ;;
          FAIL) echo "** (Mix) Request failed (:nxdomain)" >&2; exit 1 ;;
          GARBAGE) printf 'Recent releases:\\n  oops\\n' ;;
          *) printf 'Config: {:x, "~> 0.1"}\\n\\nRecent releases:\\n'
             for v in $FAKE_HEX; do printf '  %s (2026-01-01)\\n' "$v"; done
             printf '  ...\\n\\nDownloads:\\n  Yesterday: 1\\n' ;;
        esac ;;
      rustler_precompiled.download)
        case "$2" in
          Onchain.ABI.Native) crate=onchain_abi ;; Onchain.EVM) crate=onchain_evm ;;
          Onchain.Solidity) crate=onchain_solidity ;; Onchain.Tempo.Native) crate=onchain_tempo ;;
        esac
        { echo "%{"
          cat "$FAKE_GH_DIR"/* | grep "^lib$crate-" | grep -v "${FAKE_CHECKSUM_DROP:-^none$}" \\
            | while read -r n; do printf '  "%s" => "sha256:%064d",\\n' "$n" 0; done
          echo "}"; } > "checksum-Elixir.$2.exs" ;;
      *) exit 1 ;;
    esac
    """
  end

  defp gh_stub do
    """
    echo "$*" >> "$FAKE_LOG_DIR/gh.log"
    [ "$1 $2" = "release view" ] || exit 1
    if [ -n "${FAKE_GH_AUTH_FAIL:-}" ]; then
      echo "To get started with GitHub CLI, please run:  gh auth login" >&2; exit 4
    fi
    [ -f "$FAKE_GH_DIR/$3" ] || { echo "release not found" >&2; exit 1; }
    cat "$FAKE_GH_DIR/$3"
    """
  end
end
