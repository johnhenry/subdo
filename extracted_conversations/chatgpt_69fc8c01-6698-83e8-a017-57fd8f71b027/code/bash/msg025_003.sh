printf "approach1\napproach2\napproach3\n" \
  | xargs -I{} -P 3 subdo agent_alice pi "solve problem using {}"
