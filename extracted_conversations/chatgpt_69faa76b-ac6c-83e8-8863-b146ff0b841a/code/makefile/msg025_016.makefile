report:
	subdo agent_alice pi "extract data" > data.txt
	subdo agent_bob pi "summarize" < data.txt > summary.txt
	subdo agent_carla pi "format" < summary.txt > report.txt
