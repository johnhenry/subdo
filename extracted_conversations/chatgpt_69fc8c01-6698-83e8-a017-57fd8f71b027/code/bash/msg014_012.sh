sudo -u agent_alice \
  env TASK="summarize logs" \
      PRIORITY=high \
      MODEL=gpt-4 \
  run-agent
