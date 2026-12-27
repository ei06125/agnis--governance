#!/usr/bin/env bats

# ≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡
# Tests
# ≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡≡

# ============================================================================
# Test Fixtures
# ============================================================================

# ----------------------------------------------------------------------------
# @brief Write the types, labels and project a configuration describes, as if
#        that configuration were already applied.
# @param $1 Configuration file name inside config/.
build_fixtures() {
  config="$BATS_TEST_DIRNAME/../config/$1"
  jq '[.issue_types|map({name})]' "$config" > "$FIXTURES/types"
  jq '[([.intake_labels[],.area_labels[],(.issue_types[]|"type:"+(.name|ascii_downcase)),(.fields[]|select(.name|endswith("Status"))|.options[]|"status:"+(ascii_downcase|gsub(" ";"-")))]|unique|map({name:.}))]' "$config" > "$FIXTURES/labels"
  jq '
    . as $c |
    ([.fields | to_entries[] | {id:("F"+(.key|tostring)),databaseId:(100+.key),name:.value.name} +
        (if .value.options then {dataType:"SINGLE_SELECT",options:[.value.options[]|{id:.,name:.,color:"GRAY",description:""}]} else {dataType:.value.type} end)] +
     [{id:"TITLE",databaseId:1,name:"Title"},{id:"ASSIGNEES",databaseId:2,name:"Assignees"},{id:"PARENT",databaseId:3,name:"Parent issue"},{id:"PROGRESS",databaseId:4,name:"Sub-issues progress"}]) as $fields |
    {id:"PROJECT",number:12,url:"https://example.invalid/project",fields:{pageInfo:{hasNextPage:false},nodes:$fields},
     views:{pageInfo:{hasNextPage:false},nodes:[$c.views[]|{id:.name,name,layout:"BOARD_LAYOUT",filter,verticalGroupByFields:{nodes:[{name:.column}]},fields:{nodes:[$c.card_fields[] as $name|$fields[]|select(.name==$name)|{id}]}}]}}
  ' "$config" > "$FIXTURES/project"
}

# ----------------------------------------------------------------------------
# @brief Create isolated fixtures and a mock gh for each test.
setup() {
  export SCRIPT="$BATS_TEST_DIRNAME/../scripts/setup-project.sh"
  export FIXTURES="$BATS_TEST_TMPDIR"
  export PATH="$FIXTURES/bin:$PATH"
  mkdir -p "$FIXTURES/bin"
  build_fixtures kanban.json
  cat > "$FIXTURES/bin/gh" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
case "$*" in
  *'--method'*|*'--input -'*)
    echo "$*" >> "$FIXTURES/writes"
    [[ ${MOCK_WRITES:-0} == 1 ]] || { echo 'Unexpected mutation' >&2; exit 1; }
    if [[ "$*" == *'--input -'* ]]; then payload=$(cat); else payload='{}'; fi
    if [[ "$*" == *'graphql'* ]]; then
      query=$(jq -r .query <<<"$payload")
      input=$(jq -c .variables.input <<<"$payload")
      case "$query" in
        *'createIssueType'*)
          jq --argjson input "$input" '.[0] += [{name:$input.name}]' "$FIXTURES/types" > "$FIXTURES/changed"
          mv "$FIXTURES/changed" "$FIXTURES/types"
          ;;
        *'createProjectV2Field'*)
          jq --argjson input "$input" '.fields.nodes += [{id:$input.name,databaseId:(200+(.fields.nodes|length)),name:$input.name,dataType:$input.dataType} + (if $input.singleSelectOptions then {options:[$input.singleSelectOptions[]|. + {id:.name}]} else {} end)]' "$FIXTURES/project" > "$FIXTURES/changed"
          mv "$FIXTURES/changed" "$FIXTURES/project"
          ;;
        *'updateProjectV2Field'*)
          jq --argjson input "$input" '(.fields.nodes[]|select(.id==$input.fieldId)|.options) = $input.singleSelectOptions' "$FIXTURES/project" > "$FIXTURES/changed"
          mv "$FIXTURES/changed" "$FIXTURES/project"
          ;;
        *) echo "Unexpected mutation $query" >&2; exit 1 ;;
      esac
    elif [[ "$*" == *'/views'* ]]; then
      jq --argjson input "$payload" '.fields.nodes as $fields | .views.nodes += [{id:$input.name,name:$input.name,layout:"BOARD_LAYOUT",filter:$input.filter,verticalGroupByFields:{nodes:[$fields[]|select(.databaseId==$input.vertical_group_by[0])|{name}]},fields:{nodes:[$input.visible_fields[] as $id|$fields[]|select(.databaseId==$id)|{id}]}}]' "$FIXTURES/project" > "$FIXTURES/changed"
      mv "$FIXTURES/changed" "$FIXTURES/project"
    elif [[ "$*" == *'/labels'* ]]; then
      while [[ $# -gt 0 ]]; do
        if [[ "$1" == name=* ]]; then
          jq --arg name "${1#name=}" '.[0] += [{name:$name}]' "$FIXTURES/labels" > "$FIXTURES/changed"
          mv "$FIXTURES/changed" "$FIXTURES/labels"
        fi
        shift
      done
    else
      echo 'Unexpected REST mutation' >&2; exit 1
    fi
    echo '{}'
    ;;
  'api users/example') printf '{"node_id":"OWNER","type":"%s"}\n' "${MOCK_OWNER_TYPE:-User}" ;;
  'api repos/example/project --jq .node_id') echo REPO ;;
  *'repos/example/project/issue-types'*) cat "$FIXTURES/types" ;;
  *'repos/example/project/labels?'*) cat "$FIXTURES/labels" ;;
  *'projectV2(number:'*) printf '%s\n' "$*" >> "$FIXTURES/queries"; cat "$FIXTURES/project" ;;
  *) echo "Unexpected call $*" >&2; exit 1 ;;
esac
MOCK
  chmod +x "$FIXTURES/bin/gh"
}

# ============================================================================
# Test Cases
# ============================================================================

# ----------------------------------------------------------------------------
# @brief Verify that preview never writes.
@test "preview never writes" {
  run bash "$SCRIPT" --repo example/project --project 12
  [ "$status" -eq 0 ]
  [[ "$output" == *'Preview only'* ]]
  [ ! -e "$FIXTURES/writes" ]
}

# ----------------------------------------------------------------------------
# @brief Verify that already configured project is a remote no-op.
@test "already configured project is a remote no-op" {
  run bash "$SCRIPT" --repo example/project --project 12 --apply
  [ "$status" -eq 0 ]
  [ ! -e "$FIXTURES/writes" ]
}

# ----------------------------------------------------------------------------
# @brief Verify that organization owner uses organization GraphQL root.
@test "organization owner uses organization GraphQL root" {
  run env MOCK_OWNER_TYPE=Organization bash "$SCRIPT" --repo example/project --project 12
  [ "$status" -eq 0 ]
  command grep -q 'organization(login:' "$FIXTURES/queries"
}

# ----------------------------------------------------------------------------
# @brief Verify that wrong column field requires deliberate repair.
@test "wrong column field requires deliberate repair" {
  jq '.views.nodes[0].verticalGroupByFields.nodes[0].name="Other"' "$FIXTURES/project" > "$FIXTURES/changed"
  mv "$FIXTURES/changed" "$FIXTURES/project"
  run bash "$SCRIPT" --repo example/project --project 12 --apply
  [ "$status" -ne 0 ]
  [[ "$output" == *'different column field'* ]]
  [ ! -e "$FIXTURES/writes" ]
}

# ----------------------------------------------------------------------------
# @brief Verify that truncated inventory is rejected.
@test "truncated inventory is rejected" {
  jq '.fields.pageInfo.hasNextPage=true' "$FIXTURES/project" > "$FIXTURES/changed"
  mv "$FIXTURES/changed" "$FIXTURES/project"
  run bash "$SCRIPT" --repo example/project --project 12
  [ "$status" -ne 0 ]
  [ ! -e "$FIXTURES/writes" ]
}

# ----------------------------------------------------------------------------
# @brief Verify that create preview never creates a project.
@test "create preview never creates a project" {
  run bash "$SCRIPT" --repo example/project --create 'Example Board'
  [ "$status" -eq 0 ]
  [ ! -e "$FIXTURES/writes" ]
}

# ----------------------------------------------------------------------------
# @brief Verify creation and safe replay of missing configuration.
@test "apply fills missing configuration and a second apply makes no writes" {
  printf '[[]]\n' > "$FIXTURES/types"
  printf '[[]]\n' > "$FIXTURES/labels"
  jq '.views.nodes=[] | .fields.nodes |= map(select(.name=="Status" or (has("options")|not))) | (.fields.nodes[]|select(.name=="Status")|.options)=[{id:"LEGACY",name:"Todo",color:"BLUE",description:"Existing state"}]' "$FIXTURES/project" > "$FIXTURES/changed"
  mv "$FIXTURES/changed" "$FIXTURES/project"
  run env MOCK_WRITES=1 bash "$SCRIPT" --repo example/project --project 12 --apply
  [ "$status" -eq 0 ]
  jq -e '(.views.nodes|length)==5 and ([.fields.nodes[]|select(.name=="Status")|.options[]|select(.name=="To Do")|.id]==["LEGACY"])' "$FIXTURES/project"
  writes_before=$(wc -l < "$FIXTURES/writes")
  run bash "$SCRIPT" --repo example/project --project 12 --apply
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$FIXTURES/writes")" = "$writes_before" ]
}

# ----------------------------------------------------------------------------
# @brief Verify that each shipped board configuration is a no-op once applied.
@test "leadership, management and engineering configurations are no-ops once applied" {
  for name in leadership.json management.json engineering.json; do
    build_fixtures "$name"
    run bash "$SCRIPT" --repo example/project --project 12 --config "$BATS_TEST_DIRNAME/../config/$name" --apply
    [ "$status" -eq 0 ]
    [ ! -e "$FIXTURES/writes" ]
  done
}

# ----------------------------------------------------------------------------
# @brief Verify that an empty project receives every field and board of each
#        shipped configuration, and that a second apply writes nothing.
@test "leadership, management and engineering configurations fill an empty project" {
  for name in leadership.json management.json engineering.json; do
    config="$BATS_TEST_DIRNAME/../config/$name"
    build_fixtures "$name"
    printf '[[]]\n' > "$FIXTURES/types"
    printf '[[]]\n' > "$FIXTURES/labels"
    jq --slurpfile c "$config" '.views.nodes=[] | .fields.nodes |= map(select(.name as $n | $c[0].fields | map(.name) | index($n) | not))' "$FIXTURES/project" > "$FIXTURES/changed"
    mv "$FIXTURES/changed" "$FIXTURES/project"
    rm -f "$FIXTURES/writes"
    run env MOCK_WRITES=1 bash "$SCRIPT" --repo example/project --project 12 --config "$config" --apply
    [ "$status" -eq 0 ]
    jq -e --slurpfile c "$config" '
      ([.views.nodes[].name] == [$c[0].views[].name]) and
      ([$c[0].fields[].name] - [.fields.nodes[].name] == []) and
      ([$c[0].views[] as $v | .views.nodes[] | select(.name==$v.name) | .verticalGroupByFields.nodes[0].name == $v.column] | all)' "$FIXTURES/project"
    writes_before=$(wc -l < "$FIXTURES/writes")
    run bash "$SCRIPT" --repo example/project --project 12 --config "$config" --apply
    [ "$status" -eq 0 ]
    [ "$(wc -l < "$FIXTURES/writes")" = "$writes_before" ]
  done
}

# ----------------------------------------------------------------------------
# @brief Verify that a number field is created as a number and has no options.
@test "number field is created without options" {
  build_fixtures management.json
  jq -e '[.fields.nodes[]|select(.name=="Interaction points")|(.dataType=="NUMBER" and (has("options")|not))] == [true]' "$FIXTURES/project"
  jq '.views.nodes=[] | .fields.nodes |= map(select(.name!="Interaction points"))' "$FIXTURES/project" > "$FIXTURES/changed"
  mv "$FIXTURES/changed" "$FIXTURES/project"
  run env MOCK_WRITES=1 bash "$SCRIPT" --repo example/project --project 12 --config "$BATS_TEST_DIRNAME/../config/management.json" --apply
  [ "$status" -eq 0 ]
  jq -e '[.fields.nodes[]|select(.name=="Interaction points")|(.dataType=="NUMBER" and (has("options")|not))] == [true]' "$FIXTURES/project"
}

# ----------------------------------------------------------------------------
# @brief Verify that a field of another kind is never reused as a number field.
@test "existing field of another kind blocks a number field" {
  build_fixtures management.json
  jq '(.fields.nodes[]|select(.name=="Interaction points")|.dataType)="TEXT"' "$FIXTURES/project" > "$FIXTURES/changed"
  mv "$FIXTURES/changed" "$FIXTURES/project"
  run bash "$SCRIPT" --repo example/project --project 12 --config "$BATS_TEST_DIRNAME/../config/management.json" --apply
  [ "$status" -ne 0 ]
  [[ "$output" == *'not a number field'* ]]
  [ ! -e "$FIXTURES/writes" ]
}

# ----------------------------------------------------------------------------
# @brief Verify that every stage path keeps the order of the Stage field and
#        names only its options.
@test "stage paths follow the Stage field order" {
  for name in management.json engineering.json; do
    jq -e '
    ([.fields[]|select(.name=="Stage")|.options][0]) as $stages |
    (.stage_paths|length) > 0 and
    ([.stage_paths[] | . as $path | ($path|length) > 0 and ($path == [$stages[] | select(. as $s | $path | index($s))])] | all)' "$BATS_TEST_DIRNAME/../config/$name"
  done
}
