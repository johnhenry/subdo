grep -i "timeout" logs.txt \
  | head -n 20 \
  | subdo agent_alice pi "analyze these events"
