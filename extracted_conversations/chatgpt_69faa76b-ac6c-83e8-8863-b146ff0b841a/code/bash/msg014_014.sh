sudo -u agent_alice \
  env AGENT_TASK="summarize /var/log/syslog" \
  agent-runner
