Summary
Added aggregate_logs.sh to recursively scan directories for .log files.
Implemented concurrent log processing with a maximum of 4 jobs.
Extracted and deduplicated ERROR messages.
Generated a frequency-based summary.
Added sample log files for testing.
Added .gitignore to exclude generated output files.
Testing
Tested recursive log file discovery.
Verified ERROR extraction and deduplication.
Verified frequency counting.
