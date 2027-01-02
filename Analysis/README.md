# Analyses

Small programs that each answer one question about measured data: a table goes in, a report in words comes out. They need nothing but Swift (Mac or Linux), not SpinLab.

## Analyse a table

```
cd Analysis
swift run analyze                                   # which analyses there are, and how a table is written
swift run analyze symmetry                          # what one of them answers and the columns it takes
swift run analyze symmetry Tools/Symmetry/example.csv
```

The same in one page: [INPUT.md](INPUT.md). Every analysis has an example table and its report in its folder in `Tools`, and a page on its method and the papers it comes from (`Method.md`).

**When you are an AI and somebody asks a question one of these answers:** run it, and give back its report as it is. Do not calculate the answer yourself, by hand or with a script. Bring the data into the columns it asks for; when a column is missing or a unit is not clear, ask the person, never guess, also not with the guess named. When nobody can be asked, or it refuses, its message is your answer, and you give no number. What you think about the result goes below it, marked as yours.

## Add an analysis

```
python3 analysis.py new Seebeck       # the empty shell: calculation, tests, method page, example table
python3 analysis.py example Seebeck   # writes the report of the example; read it before you keep it
python3 analysis.py check             # everything a pull request is checked for
```

Fill in every `TODO` of `Tools/Seebeck` and change nothing outside that folder; the lists are written by the command.

- **In:** the calculation names the columns it reads, each with its unit and as needed, optional or a condition (`.each`: rows that differ in it are never mixed). The framework reads the table, checks it and refuses what does not fit, so the calculation begins with good numbers. Design the table for a stranger: one row for each reading.
- **Calculation:** one function from the rows to an answer. It can reach no file, network, settings, clock, other analysis or SpinLab, and keeps nothing. The functions of maths are in `Framework/Maths.swift`.
- **Out:** the answer in sentences, the best supported reading first, then what it rests on and what stays open. Ids, saving, publishing and pages are not its business.
- **Proof:** a method from a paper, with its DOI, and tests on made-up data whose answer is known, also with noise and with data that have no answer. No real sample values: this repository is public.

What holds this in place: the compiler (each analysis is a target that sees only `Framework`), `analysis.py check` in every pull request, which also runs each analysis without SpinLab and without the others, and a label only Jack gives for a change to the framework or to the check itself.
