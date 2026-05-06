# Inspect agent
finger agent_alice

# Send task
echo "Summarize logs" | write agent_alice

# Async job
mail agent_bob < task.txt

# List agents
who agents
