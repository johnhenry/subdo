subdo agent_a pi "answer" > a.txt
subdo agent_b pi "answer" > b.txt

diff a.txt b.txt
