split -l 1000 bigfile.txt chunk_

for f in chunk_*; do
  subdo agent_alice pi "summarize" < "$f" >> summary.txt
done
