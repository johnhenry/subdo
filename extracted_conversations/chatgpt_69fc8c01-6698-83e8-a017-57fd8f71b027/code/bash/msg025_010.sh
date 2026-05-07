while inotifywait -e modify logs.txt; do
  subdo agent_alice pi "check for anomalies in logs.txt"
done
