struct Order
{
	int price, quantity, shipping, tax, fee;

	int subtotal() { return price * quantity + shipping + tax + fee; }
}

struct Invoice
{
	int discount;

	int total(Order order) { return order.subtotal() - discount; }
}
