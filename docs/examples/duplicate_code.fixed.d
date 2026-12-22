int totalAfterCredit(int[] charges, int credit) {
	int total;
	foreach (price; charges)
		total += price > 0 ? price + price / 10 : 0;
	return total > credit ? total - credit : 0;
}

int partsTotal(int[] parts, int credit) { return totalAfterCredit(parts, credit); }
int laborTotal(int[] rates, int credit) { return totalAfterCredit(rates, credit); }
