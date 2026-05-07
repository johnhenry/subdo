while read task; do
  subdo agent_alice pi "$task"
  sleep 1
done < tasks.txt
