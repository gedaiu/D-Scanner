void save(string path, bool overwrite); /+
                            ^^^^^^^^^ [warn]: Parameter `overwrite` is a bool flag; split the function or use a named enum. +/

void saveReport()
{
	save("report.csv", true); /+
	                   ^^^^ [warn]: Bare `true` argument; use a named enum or a named argument. +/
}
