set -euo pipefail
# ---------------------------------------
# 1. Validate command-line arguments
# ---------------------------------------
if [[ $# -ne 1 && $# -ne 3 ]]; then
   echo "Usage: $0 <target_directory> [-o output_file]" >&2
   exit 1
fi
target_dir=$1
output_file="summary.txt"
if [[ $# -eq 3 ]]; then
   if [[ "$2" != "-o" || -z "$3" ]]; then
       echo "Error: Expected -o <output_file>." >&2
       exit 1
   fi
   output_file=$3
fi
if [[ ! -d "$target_dir" ]]; then
   echo "Error: Target directory does not exist." >&2
   exit 1
fi
if [[ ! -r "$target_dir" || ! -x "$target_dir" ]]; then
   echo "Error: Target directory is not readable or searchable." >&2
   exit 1
fi
# Make relative paths beginning with a dash safe for find.
if [[ "$target_dir" != /* ]]; then
   target_dir="./$target_dir"
fi
# ---------------------------------------
# 2. Check required commands
# ---------------------------------------
for cmd in find grep sort uniq head flock mktemp; do
   if ! command -v "$cmd" >/dev/null 2>&1; then
       echo "Error: Required command '$cmd' is unavailable." >&2
       exit 1
   fi
done
# ---------------------------------------
# 3. Create temporary workspace
# ---------------------------------------
work_dir=$(mktemp -d)
shared_file="$work_dir/errors.txt"
lock_file="$work_dir/write.lock"
files_list="$work_dir/files.nul"
counts_file="$work_dir/counts.txt"
: > "$shared_file"
: > "$lock_file"
# Track background processes.
pids=()
job_status=0
script_pid=$BASHPID
# ---------------------------------------
# 4. Cleanup function
# ---------------------------------------
cleanup() {
   local pid
   # Only the main shell performs cleanup.
   if [[ "$BASHPID" != "$script_pid" ]]; then
       return
   fi
   # Stop any workers still running.
   for pid in "${pids[@]}"; do
       kill "$pid" 2>/dev/null || true
   done
   # Wait for workers to finish before deleting temporary files.
   for pid in "${pids[@]}"; do
       wait "$pid" 2>/dev/null || true
   done
   rm -rf -- "$work_dir"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
# ---------------------------------------
# 5. Worker function
# ---------------------------------------
process_file() {
   local file=$1
   local worker_file
   local grep_status
   # Every worker gets its own temporary file.
   worker_file=$(mktemp "$work_dir/worker.XXXXXX")
   # Extract case-sensitive ERROR lines.
   if grep -F 'ERROR' -- "$file" > "$worker_file"; then
       # Append results while holding the shared-file lock.
       (
           flock -x 200
           cat -- "$worker_file" >> "$shared_file"
       ) 200>>"$lock_file"
   else
       grep_status=$?
       # grep status 1 means no matches.
       # A status greater than 1 indicates an actual error.
       if [[ "$grep_status" -gt 1 ]]; then
           rm -f -- "$worker_file"
           return "$grep_status"
       fi
   fi
   rm -f -- "$worker_file"
}
# ---------------------------------------
# 6. Wait for the oldest tracked worker
# ---------------------------------------
wait_for_oldest() {
   local pid
   pid=${pids[0]}
   if wait "$pid"; then
       :
   else
       job_status=1
   fi
   # Remove the completed PID from the array.
   pids=("${pids[@]:1}")
}
# ---------------------------------------
# 7. Find all .log files safely
# ---------------------------------------
if ! find "$target_dir" -type f -name '*.log' -print0 > "$files_list"; then
   echo "Error: Could not completely scan the target directory." >&2
   exit 1
fi
# ---------------------------------------
# 8. Start the worker pool
# ---------------------------------------
while IFS= read -r -d '' file; do
   # Start one background worker.
   process_file "$file" &
   # Store its process ID.
   pids+=("$!")
   # Never allow more than four tracked workers.
   if [[ "${#pids[@]}" -ge 4 ]]; then
       wait_for_oldest
   fi
done < "$files_list"
# Wait for all remaining workers.
while [[ "${#pids[@]}" -gt 0 ]]; do
   wait_for_oldest
done
if [[ "$job_status" -ne 0 ]]; then
   echo "Error: One or more workers failed." >&2
   exit 1
fi
# ---------------------------------------
# 9. Deduplicate and count errors
# ---------------------------------------
if [[ -s "$shared_file" ]]; then
   sort -- "$shared_file" |
       uniq -c |
       sort -k1,1nr -k2 > "$counts_file"
   # Keep only the top 10.
   head -n 10 "$counts_file" > "$output_file"
else
   : > "$output_file"
fi
# ---------------------------------------
# 10. Completion message
# ---------------------------------------
echo "Log aggregation completed successfully."
echo "Summary saved to: $output_file"
