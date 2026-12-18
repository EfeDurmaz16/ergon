# Builds the ergon CLI from the main branch. There is no release yet, so this formula is
# HEAD only: `brew install --HEAD ergon`. scripts/release/candidate.sh prints the stable
# `url` and `sha256` lines to add here once a version is tagged.
#
# Test a local checkout before anything is pushed: scripts/release/brew-test-local.sh
class Ergon < Formula
  desc "Expose chosen Swift functions and App Intents of a Mac app to AI clients"
  homepage "https://github.com/EfeDurmaz16/ergon"
  license "MIT"
  head "https://github.com/EfeDurmaz16/ergon.git", branch: "main"

  depends_on xcode: ["26.0", :build]
  depends_on macos: :sonoma

  def install
    # Homebrew puts a clang wrapper first on PATH that adds its own SDK flags. The Swift build
    # engine already passes an SDK and a response file, and the C sources of swift-syntax then
    # fail to compile. Take the wrapper off PATH so Xcode's clang runs as it does outside Homebrew.
    shims = Superenv.shims_path.to_s
    ENV["PATH"] = ENV["PATH"].split(":").reject { |dir| dir == shims }.join(":")
    # SwiftPM starts its own sandbox, which cannot nest inside Homebrew's.
    system "swift", "build", "--disable-sandbox", "-c", "release",
           "--package-path", "Tools", "--product", "ergon"
    bin.install "Tools/.build/release/ergon"
  end

  test do
    assert_match(/^ergon \d+\.\d+\.\d+/, shell_output("#{bin}/ergon --version"))
    (testpath/"Sources/Demo/Demo.swift").write <<~SWIFT
      func countWords(text: String) -> Int { text.split(separator: " ").count }
    SWIFT
    assert_match "countWords", shell_output("#{bin}/ergon scan #{testpath}")
  end
end
