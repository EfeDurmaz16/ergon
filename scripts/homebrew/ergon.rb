# TEMPLATE. NOT PUBLISHED.
#
# This formula is a draft for a future tap (EfeDurmaz16/homebrew-ergon). It only works after
# a v0.1.0 tag exists. Before publishing: tag the release, fill in sha256 from the release
# tarball (`curl -L <url> | shasum -a 256`), and run `brew install --build-from-source` and
# `brew test` against it.
class Ergon < Formula
  desc "Expose chosen Swift functions and App Intents of a Mac app to AI clients over MCP"
  homepage "https://github.com/EfeDurmaz16/ergon"
  url "https://github.com/EfeDurmaz16/ergon/archive/refs/tags/v0.1.0.tar.gz"
  sha256 "REPLACE_WITH_RELEASE_TARBALL_SHA256"
  license "MIT"
  head "https://github.com/EfeDurmaz16/ergon.git", branch: "main"

  depends_on xcode: ["26.0", :build]
  depends_on :macos
  depends_on macos: :sonoma

  def install
    system "swift", "build", "--disable-sandbox", "-c", "release",
           "--package-path", "Tools", "--product", "ergon"
    bin.install "Tools/.build/release/ergon"
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/ergon --version")
    (testpath/"Sources/Demo/Demo.swift").write <<~SWIFT
      func countWords(text: String) -> Int { text.split(separator: " ").count }
    SWIFT
    assert_match "countWords", shell_output("#{bin}/ergon scan #{testpath}")
  end
end
