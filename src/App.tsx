import { Navigate, Route, Routes } from 'react-router-dom';
import { Layout } from './components/Layout';
import { ContactsPage } from './pages/ContactsPage';
import { DashboardPage } from './pages/DashboardPage';
import { MovementsPage } from './pages/MovementsPage';
import { ProductsPage } from './pages/ProductsPage';

export default function App() {
  return (
    <Routes>
      <Route element={<Layout />}>
        <Route path="/" element={<DashboardPage />} />
        <Route path="/productos" element={<ProductsPage />} />
        <Route path="/movimientos" element={<MovementsPage />} />
        <Route path="/clientes" element={<ContactsPage kind="clients" />} />
        <Route path="/proveedores" element={<ContactsPage kind="suppliers" />} />
        <Route path="*" element={<Navigate to="/" replace />} />
      </Route>
    </Routes>
  );
}
