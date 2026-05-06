rlwrap -S "alice> " bash -c '
  while read line; do
    subdo agent_alice pi "$line"
  done
'
