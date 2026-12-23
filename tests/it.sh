#!/bin/bash

set -eu -o pipefail

function section {
	e=$'\e'
	if [ ! -z "${GITHUB_ACTION:-}" ]; then
		echo "::endgroup::"
		echo "::group::$@"
	else
		echo "$e[1m$@$e[m"
	fi
}

function error {
	echo $'\e[31;1mTests have failed.\e[m'
	exit 1
}

function cleanup {
	if [ ! -z "${GITHUB_ACTION:-}" ]; then
		echo "::endgroup::"
	fi
}

DSCANNER_DIR="$(dirname -- $( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd ))"

if [ ! -z "${GITHUB_ACTION:-}" ]; then
	echo "::group::Building d-scanner"
fi

trap cleanup EXIT
trap error ERR

if [ -z "${CI:-}" ]; then
	dub build --root="$DSCANNER_DIR"
fi

cd "$DSCANNER_DIR/tests"

# IDE APIs
# --------
# checking that reporting format stays consistent or only gets extended
diff <(../bin/dscanner --report it/autofix_ide/source_autofix.d | jq -S .) <(jq -S . it/autofix_ide/source_autofix.report.json)

diff <(../bin/dscanner --resolveMessage b16 it/autofix_ide/source_autofix.d | jq -S .) <(jq -S . it/autofix_ide/source_autofix.autofix.json)

# CLI tests
# ---------
# check that `dscanner fix` works as expected
section '1. test no changes if EOFing'
cp -v it/autofix_cli/source.d it/autofix_cli/test.d
printf "" | ../bin/dscanner fix it/autofix_cli/test.d
diff it/autofix_cli/test.d it/autofix_cli/source.d
section '2. test no changes for simple enter pressing'
cp -v it/autofix_cli/source.d it/autofix_cli/test.d
printf "\n" | ../bin/dscanner fix it/autofix_cli/test.d
diff it/autofix_cli/test.d it/autofix_cli/source.d
section '2.1. test no changes entering 0'
cp -v it/autofix_cli/source.d it/autofix_cli/test.d
printf "0\n" | ../bin/dscanner fix it/autofix_cli/test.d
diff it/autofix_cli/test.d it/autofix_cli/source.d
section '3. test change applies automatically with --applySingle'
cp -v it/autofix_cli/source.d it/autofix_cli/test.d
../bin/dscanner fix --applySingle it/autofix_cli/test.d | grep -F 'Writing changes to it/autofix_cli/test.d'
diff it/autofix_cli/test.d it/autofix_cli/fixed.d
section '4. test change apply when entering "1"'
cp -v it/autofix_cli/source.d it/autofix_cli/test.d
printf "1\n" | ../bin/dscanner fix it/autofix_cli/test.d | grep -F 'Writing changes to it/autofix_cli/test.d'
diff it/autofix_cli/test.d it/autofix_cli/fixed.d
section '5. test invalid selection reasks what to apply'
cp -v it/autofix_cli/source.d it/autofix_cli/test.d
printf "2\n-1\n1000\na\n1\n" | ../bin/dscanner fix it/autofix_cli/test.d | grep -F 'Writing changes to it/autofix_cli/test.d'
diff it/autofix_cli/test.d it/autofix_cli/fixed.d

# check that `dscanner @myargs.rst` reads arguments from file
section "Test @myargs.rst"
echo "-f" > "myargs.rst"
echo "github" >> "myargs.rst"
echo "lint" >> "myargs.rst"
echo "it/singleissue.d" >> "myargs.rst"
diff it/singleissue_github.txt <(../bin/dscanner "@myargs.rst")
rm "myargs.rst"

# check that `dscanner` and `dscanner lint` need a dscanner.ini in the current folder or a parent
section "Test lint fails without dscanner.ini"
PROJECT_DIR="$(mktemp -d)"
mkdir -p "$PROJECT_DIR/project/source/nested" "$PROJECT_DIR/project/.hidden"
cp it/singleissue.d "$PROJECT_DIR/project/source/nested/singleissue.d"
cp it/singleissue.d "$PROJECT_DIR/project/.hidden/singleissue.d"
DSCANNER="$DSCANNER_DIR/bin/dscanner"
for COMMAND in "" "lint"; do
	if (cd "$PROJECT_DIR/project/source" && "$DSCANNER" $COMMAND 2> "$PROJECT_DIR/error.txt"); then
		echo "dscanner $COMMAND succeeded without a dscanner.ini"
		false
	fi
	grep -F "No dscanner.yaml or dscanner.ini found in $PROJECT_DIR/project/source or any of its parent folders." "$PROJECT_DIR/error.txt"
done

# check that bare `dscanner` lints every subfolder of the current folder with the dscanner.ini of a parent
section "Test bare dscanner lints the current folder"
cp dscanner.ini "$PROJECT_DIR/project/dscanner.ini"
EXPECTED="::warning file=./nested/singleissue.d,line=1,endLine=1,col=5,endColumn=20,title=Warning (style_check)::Variable name 'NonMatchingName' does not match style guidelines."
diff <(echo "$EXPECTED") <(cd "$PROJECT_DIR/project/source" && "$DSCANNER" -f github)
grep -F "nested/singleissue.d(1:5)" <(cd "$PROJECT_DIR/project/source" && "$DSCANNER")

# check that `dscanner --convertConfig` needs a dscanner.ini and never overwrites a dscanner.yaml
section "Test convertConfig refuses a missing dscanner.ini and an existing dscanner.yaml"
mkdir "$PROJECT_DIR/empty"
if (cd "$PROJECT_DIR/empty" && "$DSCANNER" --convertConfig 2> "$PROJECT_DIR/error.txt"); then
	echo "dscanner --convertConfig succeeded without a dscanner.ini"
	false
fi
grep -F "No dscanner.ini found in $PROJECT_DIR/empty or any of its parent folders." "$PROJECT_DIR/error.txt"
(cd "$PROJECT_DIR/project/source" && "$DSCANNER" --convertConfig) | grep -F "Wrote $PROJECT_DIR/project/dscanner.yaml."
if (cd "$PROJECT_DIR/project/source" && "$DSCANNER" --convertConfig 2> "$PROJECT_DIR/error.txt"); then
	echo "dscanner --convertConfig overwrote a dscanner.yaml"
	false
fi
grep -F "$PROJECT_DIR/project/dscanner.yaml already exists." "$PROJECT_DIR/error.txt"

# check that the converted dscanner.yaml reports what the dscanner.ini reported
section "Test the converted dscanner.yaml lints like the dscanner.ini"
rm "$PROJECT_DIR/project/dscanner.ini"
diff <(echo "$EXPECTED") <(cd "$PROJECT_DIR/project/source" && "$DSCANNER" -f github)

# check that a dscanner.yaml wins over a dscanner.ini and that its mistakes are reported with a position
section "Test dscanner.yaml wins over dscanner.ini and reports unknown checks"
cp dscanner.ini "$PROJECT_DIR/project/dscanner.ini"
printf 'checks:\n  style:\n    enabled: false\n' > "$PROJECT_DIR/project/dscanner.yaml"
if grep -F "style_check" <(cd "$PROJECT_DIR/project/source" && "$DSCANNER" -f github); then
	echo "dscanner.ini was used although a dscanner.yaml disables style"
	false
fi
printf 'checks:\n  stile:\n    enabled: false\n' > "$PROJECT_DIR/project/dscanner.yaml"
if (cd "$PROJECT_DIR/project/source" && "$DSCANNER" 2> "$PROJECT_DIR/error.txt"); then
	echo "dscanner accepted the unknown check stile"
	false
fi
grep -F "$PROJECT_DIR/project/dscanner.yaml(2:3): unknown check \`stile\`" "$PROJECT_DIR/error.txt"

# check that a layers.json that is no layer configuration is reported in one message, not as a crash
section "Test a foreign layers.json is reported without a stack trace"
printf 'checks:\n  cross_layer_import:\n    enabled: true\n' > "$PROJECT_DIR/project/dscanner.yaml"
echo '{"layers": {"building": {"fields": {"render_height": "height"}}}}' > "$PROJECT_DIR/project/layers.json"
if (cd "$PROJECT_DIR/project/source" && "$DSCANNER" > /dev/null 2> "$PROJECT_DIR/error.txt"); then
	echo "dscanner accepted a layers.json that is no layer configuration"
	false
fi
grep -F "$PROJECT_DIR/project/layers.json: \`layers.building.fields\` has unknown key(s) render_height" "$PROJECT_DIR/error.txt"
grep -F "set \`cross_layer_import.layers_file\` in dscanner.yaml" "$PROJECT_DIR/error.txt"
if grep -F "??:?" "$PROJECT_DIR/error.txt"; then
	echo "dscanner printed a stack trace for a foreign layers.json"
	false
fi
rm -r "$PROJECT_DIR"
