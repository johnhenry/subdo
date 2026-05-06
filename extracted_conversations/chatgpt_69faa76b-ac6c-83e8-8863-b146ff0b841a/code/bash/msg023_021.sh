for a in alice bob carla; do
  subdo agent_$a pi "analyze logs" &
done
wait
