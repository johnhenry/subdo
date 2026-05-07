while read line; do
  subdo agent_alice pi "$line"
done < /tmp/agent_alice_in
