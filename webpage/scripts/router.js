(function () {
  var routes = {
    '': 'home',
    '#/': 'home',
    '#/about': 'about',
    '#/docs': 'docs'
  };

  function currentRoute() {
    return routes[window.location.hash] || 'home';
  }

  function renderRoute(resetScroll) {
    var route = currentRoute();
    var views = document.querySelectorAll('[data-route-view]');
    var links = document.querySelectorAll('[data-route-link]');

    for (var i = 0; i < views.length; i += 1) {
      views[i].hidden = views[i].getAttribute('data-route-view') !== route;
    }

    for (var j = 0; j < links.length; j += 1) {
      var active = links[j].getAttribute('data-route-link') === route;
      links[j].classList.toggle('active', active);
      if (active) {
        links[j].setAttribute('aria-current', 'page');
      } else {
        links[j].removeAttribute('aria-current');
      }
    }

    if (resetScroll) {
      window.scrollTo(0, 0);
    }
  }

  window.addEventListener('hashchange', function () {
    renderRoute(true);
  });

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', function () {
      renderRoute(false);
    });
  } else {
    renderRoute(false);
  }
})();
