module shop.web.routes;

import shop.core.order;
import shop.jobs.invoice; /+
       ^^^^^^^^^^^^^^^^^ [warn]: `shop.web` may not import `shop.jobs.invoice`. Its layers.json entry allows: shop.core. +/
