cat logs.txt \
  | subdo agent_alice pi "extract anomalies" \
  | subdo agent_bob pi "summarize" \
  | subdo agent_carla pi "format report"
