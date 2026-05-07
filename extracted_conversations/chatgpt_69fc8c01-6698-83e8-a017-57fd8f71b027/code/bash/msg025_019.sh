step1=$(subdo agent_alice pi "break problem into steps")
step2=$(echo "$step1" | subdo agent_alice pi "solve each step")
echo "$step2" | subdo agent_alice pi "summarize solution"
