cat /usr/lib/os-session-select /usr/libexec/os-session-select 2>/dev/null


printf '[terminal]\nvt = 2\n\n[default_session]\ncommand = "/usr/bin/noctalia-greeter-session -- --session KineticWE"\nuser = "greetd"\n' | sudo tee /etc/greetd/config.toml > /dev/null
