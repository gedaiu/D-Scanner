enum WriteMode { create, overwrite }

void save(string path, WriteMode mode);

void saveReport()
{
	save("report.csv", WriteMode.overwrite);
}
