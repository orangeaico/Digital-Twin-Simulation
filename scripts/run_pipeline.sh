#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$REPO_ROOT"

DEFAULT_SIM_CONFIG="text_simulation/configs/openai_config.yaml"
DEFAULT_EVAL_CONFIG="evaluation/evaluation_basic.yaml"

SIM_CONFIG_FILE="$DEFAULT_SIM_CONFIG"
EVAL_CONFIG_TEMPLATE="$DEFAULT_EVAL_CONFIG"
MAX_PERSONAS=""

RUN_ID="$(date +'%Y%m%d_%H%M%S')"
RUNS_ROOT="benchmark_runs"
RUN_DIR="$RUNS_ROOT/$RUN_ID"
LOG_DIR="$RUN_DIR/logs"
PIPELINE_LOG="$LOG_DIR/pipeline.log"
ERROR_LOG="$LOG_DIR/errors.log"
RUN_MANIFEST="$RUN_DIR/run_manifest.json"
RUN_SIM_CONFIG="$RUN_DIR/config.yaml"
RUN_EVAL_CONFIG="$RUN_DIR/evaluation_config.yaml"

print_usage() {
    echo "Usage: $0 [--config PATH] [--evaluation-config PATH] [--max_personas N]"
    echo ""
    echo "Options:"
    echo "  --config PATH             Simulation config file"
    echo "  --evaluation-config PATH  Evaluation config template"
    echo "  --max_personas N          Override max_personas for this run"
    echo ""
    echo "Examples:"
    echo "  $0"
    echo "  $0 --max_personas 5"
    echo "  $0 --config text_simulation/configs/openai_config.yaml --max_personas 10"
}

while [[ $# -gt 0 ]]; do
    case $1 in
        --config)
            SIM_CONFIG_FILE="$2"
            shift 2
            ;;
        --evaluation-config)
            EVAL_CONFIG_TEMPLATE="$2"
            shift 2
            ;;
        --max_personas)
            MAX_PERSONAS="$2"
            shift 2
            ;;
        --max_personas=*)
            MAX_PERSONAS="${1#--max_personas=}"
            shift
            ;;
        max_personas=*)
            MAX_PERSONAS="${1#max_personas=}"
            shift
            ;;
        -h|--help)
            print_usage
            exit 0
            ;;
        *)
            if [[ -z "$MAX_PERSONAS" ]]; then
                MAX_PERSONAS="$1"
                shift
            else
                echo "Unknown argument: $1" >&2
                print_usage
                exit 1
            fi
            ;;
    esac
done

if [[ ! -f "$SIM_CONFIG_FILE" ]]; then
    echo "Simulation config not found: $SIM_CONFIG_FILE" >&2
    exit 1
fi

if [[ ! -f "$EVAL_CONFIG_TEMPLATE" ]]; then
    echo "Evaluation config template not found: $EVAL_CONFIG_TEMPLATE" >&2
    exit 1
fi

mkdir -p "$LOG_DIR"
touch "$PIPELINE_LOG" "$ERROR_LOG"

exec > >(tee -a "$PIPELINE_LOG") 2> >(tee -a "$PIPELINE_LOG" "$ERROR_LOG" >&2)

timestamp_iso() {
    python3 - <<'PY'
from datetime import datetime
print(datetime.now().astimezone().isoformat())
PY
}

write_manifest() {
    python3 - "$RUN_MANIFEST" "$RUN_ID" "$MAX_PERSONAS" <<'PY'
import json
import sys
from datetime import datetime

manifest_path, run_id, requested_max = sys.argv[1:4]
requested = None if requested_max == "" else int(requested_max)

manifest = {
    "run_id": run_id,
    "status": "running",
    "started_at": datetime.now().astimezone().isoformat(),
    "finished_at": None,
    "config_snapshot": "config.yaml",
    "evaluation_config": "evaluation_config.yaml",
    "steps": {
        "convert_personas": "pending",
        "convert_questions": "pending",
        "create_simulation_input": "pending",
        "run_llm_simulations": "pending",
        "json_to_csv": "pending",
        "mad_accuracy_evaluation": "pending",
        "within_between_subjects": "pending",
        "pricing_analysis": "pending",
    },
    "artifacts": {
        "trial_dir": ".",
        "logs_dir": "logs",
        "responses_glob": "pid_*/pid_*_response.json",
        "answer_blocks_dir": "answer_blocks_llm_imputed",
        "csv_comparison_dir": "csv_comparison",
        "accuracy_evaluation_dir": "accuracy_evaluation",
        "pricing_analysis_dir": "pricing_analysis_results"
    },
    "counts": {
        "requested_max_personas": requested,
        "response_files": 0,
        "answer_block_files": 0,
        "final_error_files": 0
    }
}

with open(manifest_path, "w", encoding="utf-8") as f:
    json.dump(manifest, f, indent=2)
PY
}

set_manifest_status() {
    python3 - "$RUN_MANIFEST" "$1" "$2" <<'PY'
import json
import sys

manifest_path, status, finished_at = sys.argv[1:4]

with open(manifest_path, "r", encoding="utf-8") as f:
    manifest = json.load(f)

manifest["status"] = status
manifest["finished_at"] = None if finished_at == "" else finished_at

with open(manifest_path, "w", encoding="utf-8") as f:
    json.dump(manifest, f, indent=2)
PY
}

set_step_status() {
    python3 - "$RUN_MANIFEST" "$1" "$2" <<'PY'
import json
import sys

manifest_path, step_name, status = sys.argv[1:4]

with open(manifest_path, "r", encoding="utf-8") as f:
    manifest = json.load(f)

manifest["steps"][step_name] = status

with open(manifest_path, "w", encoding="utf-8") as f:
    json.dump(manifest, f, indent=2)
PY
}

finalize_manifest_counts() {
    local response_count=0
    local answer_block_count=0
    local final_error_count=0

    if [[ -d "$RUN_DIR" ]]; then
        response_count=$(find "$RUN_DIR" -mindepth 2 -maxdepth 2 -type f -name 'pid_*_response.json' | wc -l | tr -d ' ')
    fi

    if [[ -d "$RUN_DIR/answer_blocks_llm_imputed" ]]; then
        answer_block_count=$(find "$RUN_DIR/answer_blocks_llm_imputed" -type f -name '*.json' | wc -l | tr -d ' ')
    fi

    final_error_count=$(find "$RUN_DIR" -type f -name '*_final_error.txt' | wc -l | tr -d ' ')

    python3 - "$RUN_MANIFEST" "$response_count" "$answer_block_count" "$final_error_count" <<'PY'
import json
import sys

manifest_path, response_count, answer_block_count, final_error_count = sys.argv[1:5]

with open(manifest_path, "r", encoding="utf-8") as f:
    manifest = json.load(f)

manifest["counts"]["response_files"] = int(response_count)
manifest["counts"]["answer_block_files"] = int(answer_block_count)
manifest["counts"]["final_error_files"] = int(final_error_count)

with open(manifest_path, "w", encoding="utf-8") as f:
    json.dump(manifest, f, indent=2)
PY
}

current_manifest_status() {
    python3 - "$RUN_MANIFEST" <<'PY'
import json
import sys

with open(sys.argv[1], "r", encoding="utf-8") as f:
    manifest = json.load(f)

print(manifest["status"])
PY
}

on_exit() {
    local exit_code="$1"

    if [[ ! -f "$RUN_MANIFEST" ]]; then
        return
    fi

    local manifest_status
    manifest_status="$(current_manifest_status)"

    if [[ $exit_code -ne 0 && "$manifest_status" == "running" ]]; then
        set_manifest_status "failed" "$(timestamp_iso)"
        finalize_manifest_counts
    elif [[ $exit_code -eq 0 && "$manifest_status" == "running" ]]; then
        set_manifest_status "completed" "$(timestamp_iso)"
        finalize_manifest_counts
    fi
}

trap 'on_exit $?' EXIT

prepare_run_configs() {
    python3 - "$SIM_CONFIG_FILE" "$EVAL_CONFIG_TEMPLATE" "$RUN_SIM_CONFIG" "$RUN_EVAL_CONFIG" "$RUN_DIR" "$MAX_PERSONAS" <<'PY'
import os
import sys
import yaml

sim_config_path, eval_config_path, run_sim_config_path, run_eval_config_path, run_dir, max_personas = sys.argv[1:7]

with open(sim_config_path, "r", encoding="utf-8") as f:
    sim_config = yaml.safe_load(f)

run_dir_abs = os.path.abspath(run_dir)
sim_config["output_folder_dir"] = run_dir_abs
if max_personas != "":
    sim_config["max_personas"] = int(max_personas)

with open(run_sim_config_path, "w", encoding="utf-8") as f:
    yaml.safe_dump(sim_config, f, default_flow_style=False, sort_keys=False)

with open(eval_config_path, "r", encoding="utf-8") as f:
    eval_config = yaml.safe_load(f)

model_name = sim_config.get("model_name", eval_config.get("model_name", "LLM"))
eval_config["trial_dir"] = run_dir_abs
eval_config["model_name"] = model_name
eval_config.setdefault("evaluation", {})
eval_config["evaluation"]["model_name"] = model_name
eval_config["evaluation"]["output_dir"] = os.path.join(run_dir_abs, "accuracy_evaluation")
eval_config["evaluation"]["mad_plot_title"] = f"Digital Twin Simulation - {model_name}"

with open(run_eval_config_path, "w", encoding="utf-8") as f:
    yaml.safe_dump(eval_config, f, default_flow_style=False, sort_keys=False)
PY
}

run_required_step() {
    local step_key="$1"
    local step_label="$2"
    shift 2

    set_step_status "$step_key" "running"
    echo "Starting: $step_label"
    if "$@"; then
        set_step_status "$step_key" "completed"
        echo "Completed: $step_label"
    else
        set_step_status "$step_key" "failed"
        set_manifest_status "failed" "$(timestamp_iso)"
        finalize_manifest_counts
        echo "Failed: $step_label" >&2
        exit 1
    fi
}

run_optional_step() {
    local step_key="$1"
    local step_label="$2"
    shift 2

    set_step_status "$step_key" "running"
    echo "Starting: $step_label"
    if "$@"; then
        set_step_status "$step_key" "completed"
        echo "Completed: $step_label"
    else
        set_step_status "$step_key" "failed"
        echo "Step had issues but continuing: $step_label" >&2
    fi
}

require_matching_files() {
    local step_key="$1"
    local description="$2"
    local search_root="$3"
    local file_pattern="$4"
    local min_count="${5:-1}"
    local count=0

    if [[ -d "$search_root" ]]; then
        count=$(find "$search_root" -type f -name "$file_pattern" | wc -l | tr -d ' ')
    fi

    if (( count < min_count )); then
        set_step_status "$step_key" "failed"
        set_manifest_status "failed" "$(timestamp_iso)"
        finalize_manifest_counts
        echo "Validation failed: expected at least $min_count file(s) matching '$file_pattern' in $search_root for $description, found $count" >&2
        exit 1
    fi
}

echo "========================================="
echo "Digital Twin Structured Pipeline"
echo "========================================="
echo "Run ID: $RUN_ID"
echo "Run directory: $RUN_DIR"
echo "Simulation config: $SIM_CONFIG_FILE"
echo "Evaluation config template: $EVAL_CONFIG_TEMPLATE"
echo "Start time: $(date)"

prepare_run_configs
write_manifest

run_required_step "convert_personas" "Step 1: Convert personas" \
    poetry run python text_simulation/batch_convert_personas.py \
        --persona_json_dir data/mega_persona_json/mega_persona \
        --output_text_dir text_simulation/text_personas \
        --variant full
require_matching_files "convert_personas" "Step 1: Convert personas" "text_simulation/text_personas" "*.txt"

run_required_step "convert_questions" "Step 2: Convert question JSON to text" \
    poetry run python text_simulation/convert_question_json_to_text.py
require_matching_files "convert_questions" "Step 2: Convert question JSON to text" "text_simulation/text_questions" "*.txt"

run_required_step "create_simulation_input" "Step 3: Create text simulation input" \
    poetry run python text_simulation/create_text_simulation_input.py
require_matching_files "create_simulation_input" "Step 3: Create text simulation input" "text_simulation/text_simulation_input" "*_prompt.txt"

run_required_step "run_llm_simulations" "Step 4: Run LLM simulation" \
    poetry run python text_simulation/run_LLM_simulations.py --config "$RUN_SIM_CONFIG"
require_matching_files "run_llm_simulations" "Step 4: Run LLM simulation" "$RUN_DIR" "pid_*_response.json"
require_matching_files "run_llm_simulations" "Step 4: Run LLM simulation" "$RUN_DIR/answer_blocks_llm_imputed" "*.json"

run_required_step "json_to_csv" "Step 5: Convert JSON answer blocks to CSV" \
    poetry run python evaluation/json2csv.py --config "$RUN_EVAL_CONFIG" --all
require_matching_files "json_to_csv" "Step 5: Convert JSON answer blocks to CSV" "$RUN_DIR/csv_comparison" "*.csv"

run_optional_step "mad_accuracy_evaluation" "Step 6: Run MAD accuracy evaluation" \
    poetry run python evaluation/mad_accuracy_evaluation.py --config "$RUN_EVAL_CONFIG"

run_optional_step "within_between_subjects" "Step 7: Run within-between subjects analysis" \
    poetry run python evaluation/within_between_subjects.py --config "$RUN_EVAL_CONFIG"

run_optional_step "pricing_analysis" "Step 8: Run pricing analysis" \
    poetry run python evaluation/pricing_analysis.py --config "$RUN_EVAL_CONFIG"

set_manifest_status "completed" "$(timestamp_iso)"
finalize_manifest_counts

echo "========================================="
echo "Pipeline completed"
echo "========================================="
echo "Run directory: $RUN_DIR"
echo "Manifest: $RUN_MANIFEST"
echo "Pipeline log: $PIPELINE_LOG"
echo "Error log: $ERROR_LOG"
