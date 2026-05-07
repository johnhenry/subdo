while true; do
  task=$(redis-cli BRPOP agent_alice_queue 0 | tail -n1)
  subdo agent_alice pi "$task"
done
