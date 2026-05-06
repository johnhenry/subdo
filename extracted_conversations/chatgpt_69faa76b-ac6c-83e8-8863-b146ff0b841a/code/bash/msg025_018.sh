if [ ! -f cache.txt ]; then
  subdo agent_alice pi "expensive task" > cache.txt
fi

cat cache.txt
