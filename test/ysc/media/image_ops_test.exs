defmodule Ysc.Media.ImageOpsTest do
  use ExUnit.Case, async: true

  alias Ysc.Media.ImageOps

  @fixture_path Path.expand("../../support/fixtures/tiny.png", __DIR__)

  describe "blur_hash_from_path/3" do
    test "returns a valid blurhash string for a PNG fixture" do
      assert {:ok, hash} = ImageOps.blur_hash_from_path(@fixture_path, 4, 3)
      assert is_binary(hash)
      assert String.length(hash) > 6
      assert String.match?(hash, ~r/^[0-9A-Za-z#$%*+,\-.:;=?@\[\]^_{|}~]+$/)
    end

    test "returns error for a missing file" do
      assert {:error, _} =
               ImageOps.blur_hash_from_path(
                 "/tmp/nonexistent-#{System.unique_integer()}.png",
                 4,
                 3
               )
    end
  end

  describe "flatten_alpha/1" do
    test "flattens RGBA images onto a white background so transparent pixels do not keep hidden RGB values" do
      {:ok, rgba} =
        Image.open(
          Path.expand(
            "../../../priv/static/images/brand/logos/ysc-logo-seal-transparent-center-512.png",
            __DIR__
          )
        )

      assert Image.has_alpha?(rgba)

      assert {:ok, flattened} = ImageOps.flatten_alpha(rgba)
      refute Image.has_alpha?(flattened)
      assert Image.bands(flattened) == 3

      {:ok, [[top_left | _] | _]} = Image.to_list(flattened)
      assert top_left == [255, 255, 255]
    end
  end
end
