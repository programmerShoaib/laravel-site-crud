<?php

use Illuminate\Support\Facades\Route;
use App\Http\Controllers\ProductController;

// Redirect to products
Route::get('/', function () {
    return redirect()->route('products.index');
});

// Product CRUD routes
Route::resource('products', ProductController::class);