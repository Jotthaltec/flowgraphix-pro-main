-- Desfaz 20261127010000_status_crm_alinhado_a_loja.sql.
-- Devolve a "Rascunho" exatamente os 68 produtos alinhados em 28/11/2026
-- (lista capturada da produção antes de aplicar), sem republicar e sem renovar
-- updated_at. Só toca quem ainda está "Ativo".
alter table public.products disable trigger products_set_updated_at;

do $$
begin
  perform pg_catalog.set_config('app.publishing_product', 'on', true);
  update public.products set status = 'Rascunho'
  where status = 'Ativo' and id in (
  '0e15179e-b364-4f27-9b50-5dbcc40043e8',
  '16938335-e80c-4a7f-b32c-efea0a5bf0ad',
  '180e6d24-d3f2-4997-95c0-46b9e8631e43',
  '1fb37a8e-a7d5-422f-9f9c-154196d031f2',
  '2245a6e6-e232-4c5c-98f0-b00b5dbfe6cd',
  '26de43f4-e1b8-4e4e-823e-1378def74a58',
  '2cc1d413-9ea6-4e1f-be31-56372998bdbe',
  '3197f9c5-5295-4628-a1e3-213a86ce9367',
  '33080483-c570-4ecd-98c9-ee8ced770a69',
  '339b7f2b-e361-428d-ac7c-73d82daab0dc',
  '368b1e4b-eae1-426c-8c0d-439141fa3da2',
  '3bd69759-a83b-4ca3-9f67-bf1b090d3ffb',
  '3de7ae4b-c79a-4749-87bf-96a17f53e66a',
  '4158dc82-d190-4c42-a330-fc4a96e38152',
  '43ffe299-016a-4e5a-96fc-ff11834bc31b',
  '4ba6afa1-9b1b-4169-bc02-6f939286ef2d',
  '4e038ccf-75b7-4d7a-a103-261c73c3a33f',
  '4e6f9030-c945-40dc-8334-41c628b63c03',
  '518a03f2-cfab-4d7b-8529-0d8db0ac7049',
  '536196dc-26bb-4b4a-bc90-1be550635455',
  '563ebbbc-fd6b-4753-8890-e8c22623ab4b',
  '567d17e2-6fb2-47c7-93ab-7af1b91bc0b1',
  '5862aa28-6b07-4fb1-8b3b-844a856501a9',
  '5b9e7665-ad1a-4a63-9025-45cf8cbcc87b',
  '606d152e-0f39-42ba-88cf-3cc0f46877a1',
  '6aafc194-fef2-45f7-b35f-750e9ed83738',
  '6daa6e5b-e75b-4e31-9c36-ddbfc18451b6',
  '7881db14-6745-4602-88a6-8a658d7a5cdc',
  '7bdca1ce-e06d-485f-88e2-035235374f88',
  '7efb597c-e63d-458a-af7c-0ebd92e37cf5',
  '8321df5d-ccd2-42bb-b350-889d4c22efe3',
  '8942705f-de65-469f-b090-940ea2e53a90',
  '8aaa0722-361b-48e0-80a9-2d961b3f7f4b',
  '8d6f31c8-c2ad-49a8-8f48-e2cb8b76919d',
  '91741520-96ae-4179-b03b-9f437d211c1d',
  '92cc7636-36f0-4a90-a3b1-bf20cd55a590',
  '934d9305-e63e-4a1e-8229-d6d7c2670ba1',
  '94693963-48db-45dc-9863-9ba835fc8636',
  'a79f8efb-0820-43fc-9fc6-b1af39dd26b1',
  'ab7d1e32-e0a5-434c-9d2d-406abf813da7',
  'b26a1d0b-b93f-4cc2-b700-119738351003',
  'b854d50f-a4e0-48a7-9c17-249cff9b961d',
  'b896ef37-6a0d-41b5-8a13-801f3ba12e85',
  'bacbfd66-45c9-4ed5-9a33-355f26a98934',
  'bb9a8ac6-0b1f-4680-8350-2248a88f7a61',
  'bcd193a5-161d-4be1-ac58-916b88546d39',
  'c0aa56c9-7021-4d74-ad3f-bbaa6f16ff46',
  'cb01ef14-f169-4e76-8640-f929d3519054',
  'cd463ce7-79b0-4398-94e5-75f725df2280',
  'ce7bbb52-c069-48fe-877d-466d19472575',
  'd11468ba-02c9-4c74-b093-5feb2e59872f',
  'd1ca9caf-1aa4-4fe8-8220-7dd0f85d4a67',
  'd2693586-c9e8-490e-b31d-de4f28a4cb3d',
  'd3f1b539-49fb-4d43-853b-60cb43dcd5d1',
  'da6e7d08-651f-4c66-8b0d-d122a0aaf304',
  'dc0b4083-7b4a-4637-a383-4f3aacec1203',
  'dc88fb3b-2206-412e-88d0-33861fc40b7a',
  'dd6cca0c-49e9-4ec3-ab33-5ac838599a0f',
  'df046077-7e0c-475c-9ae8-45785c249fa6',
  'e2b4025a-b91c-4087-be06-06677ef38753',
  'e2b9bcd9-ee74-426a-98fa-a96d92e48eec',
  'e80dd7c8-1a7d-4767-9631-b04daa0c3922',
  'eb7e8040-bda2-4624-b0c5-363cb16943c3',
  'ee919852-7691-486b-81d4-a5ae4a7e2d4a',
  'f152a2d2-dde1-4df9-a1d3-557737aa3c73',
  'f3089b0b-6697-4a09-8505-22ac84ec89f6',
  'f399b0cd-5722-4975-9c4a-d03291fefe42',
  'fc1ad32d-2065-471b-b377-bf7090c4c05c'
  );
  perform pg_catalog.set_config('app.publishing_product', 'off', true);
end;
$$;

alter table public.products enable trigger products_set_updated_at;
