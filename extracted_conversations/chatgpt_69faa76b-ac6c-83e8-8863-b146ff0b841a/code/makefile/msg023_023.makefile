report:
	subdo agent_alice pi "extract data" > data.txt
	subdo agent_bob pi "summarize" < data.txt > summary.txt
