import std.algorithm : sum;

int total(int[][] batches)
{
	int result;
	foreach (batch; batches)
		result += batch.sum;
	return result;
}
