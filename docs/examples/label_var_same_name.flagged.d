void drain(int[] batches)
{
	batchesLoop: foreach (count; batches)
	{
		int batchesLoop = count; /+
		    ^^^^^^^^^^^ [warn]: Variable "batchesLoop" has the same name as a label defined on line 3. +/
		if (!batchesLoop) break batchesLoop;
	}
}
