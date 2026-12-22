struct Order { int price, quantity, shipping, tax, fee; }

struct Invoice
{
	int discount;

	int total(Order order) /+
	    ^^^^^ [warn]: `total` uses `order` 5 times and its own members 1 times; move it to `order`'s type. +/
	{
		return order.price * order.quantity + order.shipping + order.tax + order.fee - discount;
	}
}
