defmodule Ysc.Social.InstagramImageTest do
  use ExUnit.Case, async: true

  alias Ysc.Social.InstagramImage

  defp prepared_size(width, height) do
    {:ok, image} = Image.new(width, height, color: :blue)
    {:ok, prepared} = InstagramImage.prepare(image)
    {Image.width(prepared), Image.height(prepared)}
  end

  test "keeps a shape Instagram accepts" do
    assert prepared_size(1200, 800) == {1200, 800}
  end

  test "shrinks large images" do
    assert prepared_size(3000, 3000) == {1440, 1440}
  end

  test "widens a tall poster to 4:5" do
    assert prepared_size(700, 1000) == {800, 1000}
  end

  test "makes a wide banner at most 1.91:1" do
    {width, height} = prepared_size(1400, 400)
    assert width == 1400
    assert width / height <= 1.91
  end

  test "pads with white and keeps the picture in the middle" do
    {:ok, image} = Image.new(500, 1000, color: :blue)
    {:ok, prepared} = InstagramImage.prepare(image)

    assert Image.get_pixel!(prepared, 0, 500) == [255, 255, 255]
    assert Image.get_pixel!(prepared, 400, 500) == [0, 0, 255]
  end
end
