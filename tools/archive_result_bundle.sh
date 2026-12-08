#!/bin/bash
# Replaces the test's .xcresult directory with one archive of it beside it (<name>.xcresult.zip).
#
# A result bundle holds thousands of files, and after a test exits Bazel's test-setup.sh writes
# the undeclared outputs' manifest by running `stat` and `file` once per file, in bash: a bundle
# of 15,000 files takes longer than a small test's whole timeout. One archive costs it one file.
# Xcode opens the bundle once it is unzipped (`ditto -x -k tests.xcresult.zip .`).
#
# Usage: archive_result_bundle.sh [bundle]. The bundle defaults to $TEST_XCRESULT_BUNDLE_PATH,
# which rules_apple's runners set for their post_action. It never fails the test: a run without a
# bundle leaves nothing to archive, and the test's own status stays the runner's to report.
set -uo pipefail

bundle="${1:-${TEST_XCRESULT_BUNDLE_PATH:-}}"
if [[ -z "$bundle" || ! -d "$bundle" ]]; then
  exit 0
fi
archive="$bundle.zip"
rm -f "$archive"
if /usr/bin/ditto -c -k --keepParent "$bundle" "$archive"; then
  rm -rf "$bundle"
else
  echo "warning: could not archive $bundle; leaving it as a directory" >&2
  rm -f "$archive"
fi
exit 0
