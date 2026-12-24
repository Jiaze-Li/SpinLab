run_many("first", ["ExpFirstTextTests"], {"EXP_FIRST": "1"}, 1, 1)
print(subprocess.run("grep -hE '\\[FIRST\\]|error|✘' explogs/first-0.log | cut -c1-1800", shell=True, capture_output=True, text=True).stdout)
